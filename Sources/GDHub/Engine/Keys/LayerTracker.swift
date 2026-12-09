import Foundation
import os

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
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    /// O7j: how near (ns) a Button Shifter and a control's press must be for the log to say they were "together" (the race of a shifter's key
    /// report arriving a few ms after a face button's Xbox packet, or the other way round).
    static let raceWindowNs: UInt64 = 150_000_000
    /// O7j: the log says at most this many `shift:` lines in one second (a burst beyond it is counted and summarised in one line).
    static let linesPerSecond = 20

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

    // O7j: diagnostics only (what the shifters and the tracked controls did, in the engine log); nothing here changes what a press sends.
    /// The engine's clock in ns (the frames carry no time of their own); read only when a shifter or a tracked control changes.
    private let clock: () -> UInt64
    /// Called with the text of each `shift:` line, besides the log (tests).
    var onNotice: ((String) -> Void)?
    /// When each held shifter came on (by number).
    private var shifterOnAt: [Int: UInt64] = [:]
    /// The shifter that went off last, and when.
    private var lastOff: (n: Int, at: UInt64)?
    /// When each tracked control went down while Base was on (nil: it is up, or it went down in a layer), and whether the latch note was logged for it.
    private var downInBaseAt: [UInt64?] = []
    private var latchNoted: [Bool] = []
    private var windowStart: UInt64?
    private var windowCount = 0
    private var windowDropped = 0

    init(clock: @escaping () -> UInt64 = LatencyMeter.nowNs) { self.clock = clock }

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
        flushDropped()
        shifterOnAt = [:]
        lastOff = nil
        downInBaseAt = Array(repeating: nil, count: tracked.count)
        latchNoted = Array(repeating: false, count: tracked.count)
        windowStart = nil
    }

    /// The frame the pad was given: which shifters are held (in the order they were pressed), and which layer each tracked control is in.
    func step(_ frame: GamepadFrame) {
        guard isActive else { return }
        // The shifters: a newly held one goes last (it decides), one let go leaves the list.
        var now: [Int] = []
        for s in shifters where base.isActive(s.id, frame) { now.append(s.n) }
        var t: UInt64?                                              // the clock is read only when something below changes
        if now != held {
            let before = held
            held = held.filter { now.contains($0) } + now.filter { !held.contains($0) }
            noteShifters(before: before, at: stamp(&t))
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
                if latched[i] == nil {
                    latched[i] = on                                 // goes down in the layer that is on, and keeps it until it is let go
                    noteDown(i, layer: on, at: stamp(&t))
                }
                layer = latched[i]!
            } else {
                if let was = latched[i] { noteUp(i, was: was, at: &t) }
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

    // MARK: O7j: the engine log

    private func stamp(_ t: inout UInt64?) -> UInt64 {
        if let v = t { return v }
        let v = clock()
        t = v
        return v
    }

    static func layerName(_ n: Int) -> String { n == 0 ? "Base" : "Shift \(n)" }

    /// What a control sends, in the words the log uses: `pad a`, `key 5`, `Left click`, `nothing`.
    static func words(_ o: ControlOutput) -> String {
        switch o {
        case .pad(let p): return "pad " + p.rawValue
        case .key(let c): return "key " + c.name
        case .mouse, .wheel, .pointer, .stickKeys: return o.inputName ?? o.string
        default: return o.string
        }
    }

    /// What control `id` sends in `layer` (Base: its Base pick or default; a layer: its pick, else as in Base).
    private func output(of id: String, in layer: Int) -> String {
        let m = layer == 0 ? base : (layerMappings[layer] ?? base)
        return Self.words(m.effectiveOutput(id))
    }

    private func shifterID(_ n: Int) -> String { shifters.first { $0.n == n }?.id ?? "?" }

    private func ms(_ from: UInt64, _ to: UInt64) -> Int { Int((to &- from) / 1_000_000) }

    private func emit(_ text: String) {
        Self.log.notice("\(text, privacy: .public)")
        onNotice?(text)
    }

    /// One line, within the rate guard.
    private func note(_ text: String, at t: UInt64) {
        if let start = windowStart, t >= start, t &- start < 1_000_000_000 {
            // same second
        } else {
            flushDropped()
            windowStart = t
            windowCount = 0
        }
        if windowCount < Self.linesPerSecond { windowCount += 1; emit(text) } else { windowDropped += 1 }
    }

    private func flushDropped() {
        guard windowDropped > 0 else { return }
        emit("shift: \(windowDropped) more lines in the last second were not logged (over \(Self.linesPerSecond) a second)")
        windowDropped = 0
    }

    /// The shifters held changed (`held` is the new list, `before` the old one).
    private func noteShifters(before: [Int], at t: UInt64) {
        for n in before where !held.contains(n) {
            let id = shifterID(n)
            var text = "shift: \(Self.layerName(n)) off (\(id)"
            if let since = shifterOnAt[n] { text += String(format: ", held %.2f s", Double(t &- since) / 1e9) }
            text += ")"
            if let still = held.last { text += "; \(Self.layerName(still)) decides now" }
            shifterOnAt[n] = nil
            lastOff = (n, t)
            note(text, at: t)
        }
        for n in held where !before.contains(n) {
            shifterOnAt[n] = t
            var text = "shift: \(Self.layerName(n)) on (\(shifterID(n)))"
            if held.count > 1 { text += "; held " + held.map(Self.layerName).joined(separator: ", ") + ": \(Self.layerName(held.last!)) decides" }
            note(text, at: t)
            // A control that went down in Base a moment ago keeps Base until it is let go: the race of the shifter's key report arriving late.
            for i in tracked.indices where latched[i] == 0 && !latchNoted[i] {
                guard let d = downInBaseAt[i], t >= d, t &- d <= Self.raceWindowNs else { continue }
                latchNoted[i] = true
                note("shift: \(tracked[i]) went down \(ms(d, t)) ms before \(Self.layerName(n)) came on: it stays in Base until let go (latched)", at: t)
            }
        }
    }

    /// Tracked control `i` went down and is latched to `layer`.
    private func noteDown(_ i: Int, layer: Int, at t: UInt64) {
        let id = tracked[i]
        note("shift: \(id) down in \(Self.layerName(layer)) -> \(output(of: id, in: layer))", at: t)
        downInBaseAt[i] = layer == 0 ? t : nil
        latchNoted[i] = false
        if let off = lastOff, t >= off.at, t &- off.at <= Self.raceWindowNs {
            note("shift: \(id) went down \(ms(off.at, t)) ms after \(Self.layerName(off.n)) went off: \(Self.layerName(layer))", at: t)
        }
    }

    /// Tracked control `i` was let go; it was latched to `was`. Said only for a layer other than Base, or after the latch note.
    private func noteUp(_ i: Int, was: Int, at t: inout UInt64?) {
        let noted = latchNoted[i]
        downInBaseAt[i] = nil
        latchNoted[i] = false
        guard was != 0 || noted else { return }
        note("shift: \(tracked[i]) up (was in \(Self.layerName(was)))", at: stamp(&t))
    }
}
