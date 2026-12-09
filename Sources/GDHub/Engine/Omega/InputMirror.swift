import Foundation

/// The engine's input mirror of one controller (docs/plans/omega-plan.md V3-Q5, O3c): what the app cannot read for itself (the Omega's game pad is
/// the engine's alone) reaches it as changes, to the connections that subscribed and to nobody else.
///
/// - **Edges are never lost.** A button, a D-pad direction, a G-key (from the key list) or a trigger crossing half is its own entry with the
///   engine's time, in the order the engine saw it, whatever the load.
/// - **Stick and trigger movement is capped** at `EngineInputMirrorLimits.analogPerSecond` a second in all. What the cap holds back is not lost:
///   the next frame (the receiver sends about 490 a second) is compared with what was last *sent*, not with what was last seen, so the position
///   the stick rests at is always the last thing the app is told.
/// - **A finger on the touchpad** (O7c) is its own entry: touching and lifting are edges (never capped), sliding is movement (capped with the sticks,
///   a change of `fingerBand` or more from what was last sent, so the position the finger rests at is the last one the app is told).
/// - **Nothing runs while nobody subscribes.** `step` is called by the pad's hot path only while `OmegaPad.mirrorSink` is set, and that is set only
///   while a full subscriber exists (`onActiveChanged`); the unsubscribed pad does a nil check and nothing else.
/// - **Two kinds of subscriber** (O7h). A *full* one hears everything above. A *zones-only* one (the strip on the Mac's screen, subscribed all the time,
///   with GDHub's window closed or the app quit) hears only the TrackPad Shifters' entries (`zone`), and the snapshot of them when it subscribes:
///   it never sets the pad's frame or key hooks (`onActiveChanged` follows the full ones), only the zone hook (`onZonesActiveChanged`, set while
///   any subscriber exists), so with only the strip subscribed the pad's hot path is still one nil check and no frame is encoded.
///
/// Confined to the engine's `vhidQueue`, like the pad it mirrors: `add`, `remove` and `step` are called there (`EngineInputMirrors` hops).
final class InputMirror: @unchecked Sendable {
    private struct Subscriber {
        let token: String
        let send: ([EngineInputEntry]) -> Void
    }

    let device: String
    /// Which controls it reports. Replaced (`setMap`) when the controller's learned keys change.
    private(set) var map: InputMirrorMap
    private let clock: () -> UInt64
    /// Everything (frames, keys, usages, zones), and the TrackPad Shifters' zones alone.
    private var subscribers: [Subscriber] = []
    private var zoneSubscribers: [Subscriber] = []

    // What was last sent, per control (parallel to the map's lists).
    private var downs: [Bool]
    private var triggerHalf: [Bool]
    private var triggerValue: [Int]
    private var stickX: [Int]
    private var stickY: [Int]
    // The fingers (slot 0 and 1): whether each was last sent as touching, and where.
    private var fingerDown = [false, false]
    private var fingerX = [0, 0]
    private var fingerY = [0, 0]
    private var lastAnalogNs: UInt64 = 0
    private var analogSent = false

    /// The merged frame as it is now (the pad's), for the snapshot a first subscriber gets.
    var currentFrame: () -> GamepadFrame = { GamepadFrame() }
    /// The TrackPad Shifter that decides now and the zones pressed (0-based), for the snapshot a first subscriber gets (O7f).
    var currentZones: () -> (shifter: String?, pressed: [Int]) = { (nil, []) }
    /// What the strip shows for TrackPad Shifter `id` in the profile in force (its zones and its control's label), nil when the engine has none: set by the
    /// pad (O7h). It is read when a shifter starts to decide (and for a snapshot), never on the pad's hot path.
    var zoneDetail: (String) -> (set: TrackpadZoneSet, label: String)? = { _ in nil }
    /// Called when the first full subscriber arrives (true) and the last one leaves (false): the pad hooks its frame and key sinks here.
    var onActiveChanged: ((Bool) -> Void)?
    /// Called when the first subscriber of either kind arrives (true) and the last one leaves (false): the pad hooks its zone sink here.
    var onZonesActiveChanged: ((Bool) -> Void)?

    // Counts, for the engine's log and the tests.
    private(set) var stepsRun: UInt64 = 0
    private(set) var entriesSent: UInt64 = 0

    init(device: String, map: InputMirrorMap = InputMirrorMap(), clock: @escaping () -> UInt64 = LatencyMeter.nowNs) {
        self.device = device
        self.map = map
        self.clock = clock
        downs = Array(repeating: false, count: map.digitals.count)
        triggerHalf = Array(repeating: false, count: map.triggers.count)
        triggerValue = Array(repeating: 0, count: map.triggers.count)
        stickX = Array(repeating: 0, count: map.sticks.count)
        stickY = Array(repeating: 0, count: map.sticks.count)
    }

    /// Anyone is subscribed, of either kind.
    var isOn: Bool { !subscribers.isEmpty || !zoneSubscribers.isEmpty }
    /// Subscribers of either kind, and of each.
    var subscriberCount: Int { subscribers.count + zoneSubscribers.count }
    var fullSubscriberCount: Int { subscribers.count }
    var zoneSubscriberCount: Int { zoneSubscribers.count }

    // MARK: Subscribers

    /// A client subscribes (a second subscription under the same token replaces the first). What is held now is its first message: everything for a
    /// full subscriber, the TrackPad Shifters' state for a zones-only one (`zonesOnly`).
    func add(token: String, zonesOnly: Bool = false, send: @escaping ([EngineInputEntry]) -> Void) {
        subscribers.removeAll { $0.token == token }
        zoneSubscribers.removeAll { $0.token == token }
        let firstOfAny = subscribers.isEmpty && zoneSubscribers.isEmpty
        let firstFull = subscribers.isEmpty && !zonesOnly
        if firstFull {
            absorb(currentFrame())
            lastAnalogNs = 0
            analogSent = false
        }
        let subscriber = Subscriber(token: token, send: send)
        if zonesOnly { zoneSubscribers.append(subscriber) } else { subscribers.append(subscriber) }
        if firstFull { onActiveChanged?(true) }
        if firstOfAny { onZonesActiveChanged?(true) }
        let held = zonesOnly ? zoneSnapshot(atNs: clock()) : snapshot(atNs: clock())
        if !held.isEmpty { send(held) }
    }

    /// The client unsubscribed or its connection ended. The last full one out switches the pad's frame and key sinks off, the last one of either kind its zone sink.
    func remove(token: String) {
        let hadFull = !subscribers.isEmpty, hadAny = hadFull || !zoneSubscribers.isEmpty
        subscribers.removeAll { $0.token == token }
        zoneSubscribers.removeAll { $0.token == token }
        if hadFull, subscribers.isEmpty { onActiveChanged?(false) }
        if hadAny, subscribers.isEmpty, zoneSubscribers.isEmpty { onZonesActiveChanged?(false) }
    }

    // MARK: A key no control owns

    /// A key of the controller's keyboard interface that no G-key and no learned control owns went down or up (`OmegaPad`, only while a client is
    /// subscribed). Sent to every subscriber at once, in order with the edges: never capped, never dropped.
    func usage(_ usage: Int, down: Bool, atNs t: UInt64) {
        guard !subscribers.isEmpty else { return }          // full subscribers only
        stepsRun &+= 1
        entriesSent &+= 1
        let entry = EngineInputEntry.usage(usage, down: down, tNs: t)
        for s in subscribers { s.send([entry]) }
    }

    // MARK: A TrackPad Shifter

    /// The TrackPad Shifter that decides changed (with its zones and label, `zoneDetail`), or a zone of it went down or up (`OmegaPad`, only while a client of
    /// either kind is subscribed). Sent to every subscriber at once, in order with the edges: never capped, never dropped. Zones are 1-based on the wire.
    func zone(_ event: TrackpadZoneEvent, atNs t: UInt64) {
        guard !subscribers.isEmpty || !zoneSubscribers.isEmpty else { return }
        stepsRun &+= 1
        entriesSent &+= 1
        let entry: EngineInputEntry
        switch event {
        case .engaged(let shifter):
            // "None decides" names no shifter on the wire except the one that let go: the app clears whatever it had.
            entry = shifter.map { engagedEntry($0, atNs: t) } ?? EngineInputEntry.zone("", 0, down: false, tNs: t)
        case .zone(let shifter, let zone, let down):
            entry = EngineInputEntry.zone(shifter, zone + 1, down: down, tNs: t)
        }
        for s in subscribers { s.send([entry]) }
        for s in zoneSubscribers { s.send([entry]) }
    }

    /// "`shifter` decides", with what its strip shows.
    private func engagedEntry(_ shifter: String, atNs t: UInt64) -> EngineInputEntry {
        guard let detail = zoneDetail(shifter) else { return EngineInputEntry.zone(shifter, 0, down: true, tNs: t) }
        return EngineInputEntry.engaged(shifter, set: EngineZoneSet(detail.set), label: detail.label, tNs: t)
    }

    // MARK: A new map

    /// The controller's learned keys changed: `newMap` says which controls are buttons now. What was last sent is kept for every control that is
    /// still reported, a control that is no longer reported and was down is told let go, and then the frame as it is now is stepped, so a control
    /// that just became a button is told if it is held.
    func setMap(_ newMap: InputMirrorMap) {
        guard newMap != map else { return }
        let oldDigitals = map.digitals
        let wasDown = Dictionary(uniqueKeysWithValues: zip(oldDigitals, downs))
        let oldTriggers = Dictionary(uniqueKeysWithValues: zip(map.triggers.map(\.id), zip(triggerHalf, triggerValue)))
        let oldSticks = Dictionary(uniqueKeysWithValues: zip(map.sticks.map(\.id), zip(stickX, stickY)))
        map = newMap
        downs = newMap.digitals.map { wasDown[$0] ?? false }
        triggerHalf = newMap.triggers.map { oldTriggers[$0.id]?.0 ?? false }
        triggerValue = newMap.triggers.map { oldTriggers[$0.id]?.1 ?? 0 }
        stickX = newMap.sticks.map { oldSticks[$0.id]?.0 ?? 0 }
        stickY = newMap.sticks.map { oldSticks[$0.id]?.1 ?? 0 }
        guard !subscribers.isEmpty else { return }
        let t = clock()
        let gone = oldDigitals.filter { id in wasDown[id] == true && !newMap.digitals.contains(id) }
        if !gone.isEmpty {
            let out = gone.map { EngineInputEntry.edge($0, down: false, tNs: t) }
            entriesSent &+= UInt64(out.count)
            for s in subscribers { s.send(out) }
        }
        step(currentFrame(), atNs: t)
    }

    // MARK: A frame

    /// The merged frame of one packet (or key report) at `t`. Sends what changed since what was last sent, to every subscriber.
    func step(_ f: GamepadFrame, atNs t: UInt64) {
        guard !subscribers.isEmpty else { return }
        stepsRun &+= 1
        var out: [EngineInputEntry] = []
        for i in map.digitals.indices {
            let d = map.isDown(i, f)
            if d != downs[i] {
                downs[i] = d
                out.append(.edge(map.digitals[i], down: d, tNs: t))
            }
        }
        for i in map.triggers.indices {
            let v = map.value(map.triggers[i], f)
            let half = v >= EngineInputMirrorLimits.triggerHalf
            if half != triggerHalf[i] {                                  // crossing half: an edge, carrying the value
                triggerHalf[i] = half
                triggerValue[i] = v
                out.append(.trigger(map.triggers[i].id, down: half, value: v, tNs: t))
            }
        }
        // A finger touching or lifting is an edge; where it slides to is movement (below).
        for n in 0..<2 {
            let p = n == 0 ? f.touch.first : f.touch.second
            if let p {
                if !fingerDown[n] {
                    fingerDown[n] = true; fingerX[n] = Int(p.x); fingerY[n] = Int(p.y)
                    out.append(.finger(n + 1, down: true, x: Int(p.x), y: Int(p.y), tNs: t))
                }
            } else if fingerDown[n] {
                fingerDown[n] = false
                out.append(.finger(n + 1, down: false, tNs: t))
            }
        }
        // Movement only: at most one send in every `analogIntervalNs`; the first one after a quiet time goes at once.
        if !analogSent || t &- lastAnalogNs >= EngineInputMirrorLimits.analogIntervalNs {
            let before = out.count
            for i in map.triggers.indices {
                let v = map.value(map.triggers[i], f)
                let old = triggerValue[i]
                guard v != old, abs(v - old) >= EngineInputMirrorLimits.triggerBand || v == 0 || v == 1023 else { continue }
                triggerValue[i] = v
                out.append(.trigger(map.triggers[i].id, down: nil, value: v, tNs: t))
            }
            for i in map.sticks.indices {
                let p = map.position(map.sticks[i], f)
                let band = EngineInputMirrorLimits.stickBand
                let moved = abs(p.x - stickX[i]) >= band || abs(p.y - stickY[i]) >= band
                let rest = p.x == 0 && p.y == 0 && (stickX[i] != 0 || stickY[i] != 0)
                guard moved || rest else { continue }
                stickX[i] = p.x; stickY[i] = p.y
                out.append(.stick(map.sticks[i].id, x: p.x, y: p.y, tNs: t))
            }
            for n in 0..<2 where fingerDown[n] {
                guard let p = n == 0 ? f.touch.first : f.touch.second else { continue }
                let band = EngineInputMirrorLimits.fingerBand
                guard abs(Int(p.x) - fingerX[n]) >= band || abs(Int(p.y) - fingerY[n]) >= band else { continue }
                fingerX[n] = Int(p.x); fingerY[n] = Int(p.y)
                out.append(.finger(n + 1, slidTo: Int(p.x), Int(p.y), tNs: t))
            }
            if out.count > before { lastAnalogNs = t; analogSent = true }
        }
        guard !out.isEmpty else { return }
        entriesSent &+= UInt64(out.count)
        for s in subscribers { s.send(out) }
    }

    // MARK: Snapshot

    /// Takes `f` as the state already sent (nothing is emitted): what the first subscriber's snapshot is made from.
    private func absorb(_ f: GamepadFrame) {
        for i in map.digitals.indices { downs[i] = map.isDown(i, f) }
        for i in map.triggers.indices {
            let v = map.value(map.triggers[i], f)
            triggerValue[i] = v
            triggerHalf[i] = v >= EngineInputMirrorLimits.triggerHalf
        }
        for i in map.sticks.indices {
            let p = map.position(map.sticks[i], f)
            stickX[i] = p.x; stickY[i] = p.y
        }
        for n in 0..<2 {
            let p = n == 0 ? f.touch.first : f.touch.second
            fingerDown[n] = p != nil
            fingerX[n] = Int(p?.x ?? 0); fingerY[n] = Int(p?.y ?? 0)
        }
    }

    /// What is held in what was last sent, as entries stamped `t`: nothing when everything is at rest.
    private func snapshot(atNs t: UInt64) -> [EngineInputEntry] {
        var out: [EngineInputEntry] = []
        for i in map.digitals.indices where downs[i] { out.append(.edge(map.digitals[i], down: true, tNs: t)) }
        for i in map.triggers.indices where triggerValue[i] > 0 {
            out.append(.trigger(map.triggers[i].id, down: triggerHalf[i], value: triggerValue[i], tNs: t))
        }
        for i in map.sticks.indices where stickX[i] != 0 || stickY[i] != 0 {
            out.append(.stick(map.sticks[i].id, x: stickX[i], y: stickY[i], tNs: t))
        }
        for n in 0..<2 where fingerDown[n] { out.append(.finger(n + 1, down: true, x: fingerX[n], y: fingerY[n], tNs: t)) }
        out += zoneSnapshot(atNs: t)
        return out
    }

    /// The TrackPad Shifter that decides now, with its zones and label, and the zones pressed, as entries stamped `t`: nothing when none decides.
    private func zoneSnapshot(atNs t: UInt64) -> [EngineInputEntry] {
        let zones = currentZones()
        guard let shifter = zones.shifter else { return [] }
        var out = [engagedEntry(shifter, atNs: t)]
        for k in zones.pressed { out.append(.zone(shifter, k + 1, down: true, tNs: t)) }
        return out
    }
}
