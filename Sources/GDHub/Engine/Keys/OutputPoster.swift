import Foundation
import CoreGraphics
import os

/// What a key, a mouse button or a wheel step is, once it is held down by a control: the three things the poster sends.
enum PostedOutput: Hashable, Sendable {
    case key(KeyChord)
    case mouse(MouseButton)
    case wheel(WheelStep)

    /// Nil for the outputs that are not key, mouse or wheel (the pad's, nothing, the stick choices).
    init?(_ o: ControlOutput) {
        switch o {
        case .key(let c): self = .key(c)
        case .mouse(let b): self = .mouse(b)
        case .wheel(let w): self = .wheel(w)
        default: return nil
        }
    }

    var controlOutput: ControlOutput {
        switch self {
        case .key(let c): return .key(c)
        case .mouse(let b): return .mouse(b)
        case .wheel(let w): return .wheel(w)
        }
    }
}

/// Why everything held was let go (for the log; the poster does the same for each, except `permissionLost`, which cannot post a key-up).
enum ReleaseReason: String, Sendable {
    case controllerGone, sleep, mappingChanged, holdEnded, engineStopped, guiInFront, editing, permissionLost, crashReplay
    /// A Developer run began: it owns the keyboard, the mouse and the pad, so even the trackpad lets go.
    case developerRun
    /// The way keys go out changed (the driver's keyboard and mouse came up or went): what was held on the old way is let go there.
    case pathChanged
}

/// The pointer's stick vectors, written by the router on every frame that moves a stick and read by the poster's pointer timer. Two slots, one
/// per stick; a lock around two small structs, nothing allocated.
final class PointerInput: @unchecked Sendable {
    struct Slot: Equatable {
        var x = 0.0, y = 0.0
        var speed: PointerSpeed?
        /// True when the stick is outside the pointer's dead zone.
        var isActive: Bool { speed != nil && hypot(x, y) > PointerMath.innerDeadZone }
    }

    private let slots = Locked<(Slot, Slot)>((Slot(), Slot()))

    func set(slot: Int, x: Double, y: Double, speed: PointerSpeed?) {
        slots.update { s in
            let v = Slot(x: x, y: y, speed: speed)
            if slot == 0 { s.0 = v } else { s.1 = v }
        }
    }

    func clear() { slots.update { $0 = (Slot(), Slot()) } }
    func snapshot() -> (Slot, Slot) { slots.get() }
}

/// What the router asks of the poster. The poster is the only implementation; the router's tests use a recorder.
protocol OutputPosting: AnyObject {
    var pointerInput: PointerInput { get }
    /// `source` (a control id, or "left_stick.up" for a stick's key) holds `output` down (`down`) or lets it go. Sources share outputs: a key two
    /// controls send is down while either holds it, and goes up with the last.
    func press(source: String, output: PostedOutput, down: Bool)
    /// A stick moved into the pointer's range: the pointer timer starts (it stops itself when both sticks are back inside the dead zone).
    func pointerWake()
    /// Lets go of everything held. `wait`: returns when the key-ups are posted (sleep, shutdown).
    func releaseAll(_ reason: ReleaseReason, wait: Bool)
    /// Some control is mapped to send keys or mouse: the permission is watched (every 5 s) while that is so.
    func setNeeded(_ needed: Bool)
}

/// What the screens show of posting: it is wanted (some control sends a key or mouse output), macOS allows it, and the driver's keyboard and
/// mouse are up (`driver`: keys can be sent without the permission).
struct OutputPostingStatus: Equatable, Sendable {
    var needed = false
    var allowed = false
    var driver = false

    /// Keys can be sent now: through the driver's devices, or as events with macOS's permission.
    var canSend: Bool { driver || allowed }
}

/// Puts the keyboard and mouse events of the controls into the system, on its own serial queue (user-interactive; never the pad's).
///
/// The rules (docs/plans/app-profiles-plan.md, "K"):
/// - **Nothing is posted as an event without `CGPreflightPostEventAccess()`** (an untrusted post makes macOS show its Accessibility dialog). It
///   is read at `start()` and every 5 s while a key or mouse output is mapped; a loss lets everything go without posting. **The driver's
///   keyboard and mouse need no permission** (docs/plans/driver-keyboard-mouse-plan.md): while they are up, everything goes out through them
///   (`DriverHIDSink`), and a missing or lost permission changes nothing. Each held output remembers the way it went down on, and its release
///   goes the same way; when the way changes, what was held on the old one is let go there first.
/// - **Keys, mouse buttons and wheel steps are held back while GDHub is in front, while a Developer run is open, and for `editingGraceNs`
///   (1.5 s) after the app's editing level was set** (Mapping mode, Profiles mode, a learn, Edit layout); each coming on lets go of everything
///   held. The owner's rule is only "nothing is posted while GDHub itself is in front"; the editing level covers just the gap of the front-app
///   look (once a second, `FrontAppWatcher.interval` 1 s + 100 ms leeway, so up to a second late). After the grace GDHub in front decides alone:
///   Mapping left on with a game in front posts keys (O7g; it held every key back in the game before). **The one exception is the trackpad**
///   (`PostingRule.trackpad`, O7d): a pointing device the owner uses on GDHub's own window and while Mapping or Profiles is open, as a real
///   mouse is. The trackpad is held back only by "no way out", the engine stopping and a Developer run (`setDeveloperRun`); GDHub coming to the
///   front and the editing level letting go leave its held click alone.
/// - **A held-back press says why, once** (`HoldBackReason`): one notice in the engine log when the reason differs from the last one logged, and
///   the remembered reason is cleared when a press goes out. Only on the poster's queue; nothing per frame.
/// - **Everything held is let go** (a key-up or button-up each) on `releaseAll`: the controller going away, sleep, a new mapping, the hold
///   ending, the engine stopping. The journal (`HeldJournalStoring`) is written before a key goes down, and replayed at the next `start()`.
/// - A held mouse button makes pointer moves drags. The wheel repeats while held (after 300 ms, every 80 ms). A stick moving the pointer
///   moves it every 4 ms (`PointerMath`).
final class OutputPoster: OutputPosting, @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    static let permissionPollNs: UInt64 = 5_000_000_000
    static let wheelRepeatDelayNs: UInt64 = 300_000_000
    static let wheelRepeatEveryNs: UInt64 = 80_000_000
    static let pointerTickNs: UInt64 = 4_000_000
    /// How long after the editing level was set it holds keys back: the front-app look is once a second (`FrontAppWatcher.interval`, 1 s) with
    /// 100 ms of leeway, plus a margin, so GDHub coming to the front is seen by then. After it, GDHub in front decides alone.
    static let editingGraceNs: UInt64 = 1_500_000_000

    let queue: DispatchQueue
    let pointerInput = PointerInput()
    private let sink: OutputEventSink
    /// The driver's keyboard and mouse (`DriverHIDSink`); nil where there is none (the tests' default).
    private let driverSink: OutputEventSink?
    private let access: PostEventAccessChecking
    private let scheduler: SinkScheduler
    private let clock: () -> UInt64
    private let journal: HeldJournalStoring?
    private let statusBox = Locked(OutputPostingStatus())

    /// Called on `queue` when `status` changed (the engine's status file is rewritten).
    var onStatusChange: (() -> Void)?

    /// - Parameter queue: serial. Production: user-interactive. Every timer of `scheduler` must run its block on this queue.
    init(sink: OutputEventSink, driverSink: OutputEventSink? = nil, access: PostEventAccessChecking = SystemPostEventAccess(),
         scheduler: SinkScheduler? = nil,
         queue: DispatchQueue = DispatchQueue(label: "com.interlinked.gdhub.poster", qos: .userInteractive),
         clock: @escaping () -> UInt64 = LatencyMeter.nowNs, journal: HeldJournalStoring? = nil) {
        self.queue = queue
        self.sink = sink
        self.driverSink = driverSink
        self.access = access
        self.scheduler = scheduler ?? DispatchSinkScheduler(queue: queue)
        self.clock = clock
        self.journal = journal
    }

    /// Any thread.
    var status: OutputPostingStatus { statusBox.get() }

    // MARK: State (queue-confined)

    private var allowed = false
    /// The driver's keyboard and mouse are up (`setDriverPath`).
    private var driverUp = false
    /// The way keys went out when `syncRoute` last looked; what is held went down on it.
    private var lastRoute: OutputRoute?
    private var routes: [PostedOutput: OutputRoute] = [:]       // the way each held key or button went down on
    private var testKeyGeneration = 0
    private var needed = false
    private var guiFront = false
    private var editing = false
    /// When the editing level was set (the poster's clock): keys are held back for `editingGraceNs` after it.
    private var editingSince: UInt64 = 0
    /// The reason of the last held-back press that was logged; cleared when a press goes out.
    private var lastHoldBack: HoldBackReason?
    /// Called with the text of each hold-back notice, besides the log (tests).
    var onHoldBackNotice: ((String) -> Void)?
    /// A Developer run is open (the app says so with a level of its own, `EngineCommand.setDeveloperRun`): it holds the trackpad back too.
    private var developerRun = false
    private var stopped = false
    private var sources: [String: PostedOutput] = [:]
    private var refs: [PostedOutput: Int] = [:]                 // key and mouse outputs that are down, and how many sources hold each
    private var wheelTimers: [String: SinkTimer] = [:]
    private var permissionTimer: SinkTimer?
    private var pointerTimer: SinkTimer?
    private var carries = (PointerMath.Carry(), PointerMath.Carry())
    private var lastPointerTick: UInt64 = 0
    private var displays: [CGRect] = []
    private var displaysAt: UInt64 = 0
    private var testGeneration = 0

    /// The way keys go out now: the driver's devices while they are up, else events if macOS allows them, else none.
    private var currentRoute: OutputRoute? {
        if driverUp, driverSink != nil { return .driver }
        return allowed ? .events : nil
    }

    private func sink(for route: OutputRoute) -> OutputEventSink { route == .driver ? (driverSink ?? sink) : sink }
    private var routeSink: OutputEventSink { currentRoute.map { sink(for: $0) } ?? sink }

    /// A key-up can go out on `route`: always through the driver, as an event only with the permission.
    private func canSend(on route: OutputRoute) -> Bool { route == .driver || allowed }

    /// Which gates hold an output back. One rule for each kind of output, here and nowhere else (`mayPost(_:)`).
    enum PostingRule {
        /// Keys, a control's mouse button or wheel, a stick's pointer, a half's own pick: a way out, not stopped, GDHub not in front, no Developer
        /// run, and the editing level not set within its grace.
        case keys
        /// The touchpad as a trackpad (O7d): a way out, not stopped, no Developer run. It works with GDHub in front and while Mapping or Profiles is open.
        case trackpad
    }

    /// Why a press was held back (the words of the notice: `keys: a press was held back (<rawValue>)`).
    enum HoldBackReason: String, Equatable, Sendable {
        case guiFront = "GDHub is in front"
        case mappingOpen = "Mapping or Profiles is open in GDHub"
        case developerRun = "a Developer run"
        case noWayOut = "no way out: no permission and no driver keyboard"
        case stopped = "stopped"
    }

    /// The reason the gates hold a press of `rule` back, or nil when it may go out. The one place the gates are decided (a pure function of what
    /// the poster knows). `editingFor` is how long the editing level has been set (nil when it is not).
    static func holdBackReason(rule: PostingRule, stopped: Bool, hasRoute: Bool, guiFront: Bool, developerRun: Bool, editingFor: UInt64?) -> HoldBackReason? {
        if stopped { return .stopped }
        if !hasRoute { return .noWayOut }
        switch rule {
        case .keys:
            if guiFront { return .guiFront }
            if developerRun { return .developerRun }
            if let editingFor, editingFor < editingGraceNs { return .mappingOpen }
            return nil
        case .trackpad:
            return developerRun ? .developerRun : nil
        }
    }

    private func holdBackReason(_ rule: PostingRule) -> HoldBackReason? {
        var editingFor: UInt64?
        if editing { editingFor = clock() &- editingSince }
        return Self.holdBackReason(rule: rule, stopped: stopped, hasRoute: currentRoute != nil, guiFront: guiFront, developerRun: developerRun, editingFor: editingFor)
    }

    private func mayPost(_ rule: PostingRule) -> Bool { holdBackReason(rule) == nil }

    private var canPost: Bool { mayPost(.keys) }

    /// One notice when a press was held back for a reason other than the last one logged.
    private func noteHeldBack(_ reason: HoldBackReason) {
        guard reason != lastHoldBack else { return }
        lastHoldBack = reason
        let text = "keys: a press was held back (\(reason.rawValue))"
        Self.log.notice("\(text, privacy: .public)")
        onHoldBackNotice?(text)
    }

    /// The rule a held source falls under: the trackpad's own clicks, else keys.
    private static func rule(ofSource source: String) -> PostingRule { isTrackpadSource(source) ? .trackpad : .keys }
    private static func isTrackpadSource(_ source: String) -> Bool { source == trackpadClickSource || source == trackpadTapSource }

    private func publish() {
        let new = OutputPostingStatus(needed: needed, allowed: allowed, driver: driverUp && driverSink != nil)
        if statusBox.update({ let changed = $0 != new; $0 = new; return changed }) { onStatusChange?() }
    }

    // MARK: Start, permission

    /// Reads the permission, lets go of what the last run left held (the journal), and starts watching the permission if a key or mouse output
    /// is already mapped. Any thread.
    func start() {
        queue.async { [self] in
            stopped = false
            allowed = access.isAllowed()
            lastRoute = currentRoute
            publish()
            replayJournal()
            if needed { startPermissionTimer() }
        }
    }

    /// Any thread.
    func setNeeded(_ on: Bool) {
        queue.async { [self] in
            guard on != needed else { return }
            needed = on
            if on { refreshPermission(); startPermissionTimer() } else { permissionTimer?.cancel(); permissionTimer = nil }
            publish()
        }
    }

    private func startPermissionTimer() {
        guard permissionTimer == nil else { return }
        permissionTimer = scheduler.every(Self.permissionPollNs) { [weak self] in self?.refreshPermission() }
    }

    private func refreshPermission() { applyPermission(access.isAllowed()) }

    /// The permission as just read. On the driver path it changes nothing (the driver's devices need none); on events a loss lets everything go
    /// without posting.
    private func applyPermission(_ now: Bool) {
        guard now != allowed else { return }
        allowed = now
        if !now {
            if lastRoute == .events {
                Self.log.notice("keys and mouse: permission lost; everything held is let go")
                performRelease(.permissionLost)
            } else {
                Self.log.notice("keys and mouse: permission lost (the driver's devices need none)")
            }
        } else {
            Self.log.notice("keys and mouse: permission granted")
        }
        syncRoute()
        publish()
    }

    // MARK: The way keys go out

    /// The driver's keyboard and mouse came up (both) or went. Any thread.
    func setDriverPath(_ up: Bool) {
        queue.async { [self] in
            guard driverSink != nil, driverUp != up else { return }
            driverUp = up
            Self.log.notice("keys and mouse: the driver's keyboard and mouse are \(up ? "up" : "not up", privacy: .public)")
            syncRoute()
            publish()
        }
    }

    /// On every change of what the way depends on: when the way is another one now, everything held on the old way is let go there first.
    private func syncRoute() {
        let now = currentRoute
        guard now != lastRoute else { return }
        lastRoute = now
        if !refs.isEmpty || !sources.isEmpty || !wheelTimers.isEmpty { performRelease(.pathChanged) }
    }

    // MARK: Gates

    /// GDHub itself is in front (its window list owner): nothing is sent, and what is held is let go. Any thread.
    func setGUIFront(_ front: Bool) {
        queue.async { [self] in
            guard front != guiFront else { return }
            guiFront = front
            if front { performRelease(.guiInFront) }
        }
    }

    /// The app's editing level (Mapping mode, Profiles mode, a learn, Edit layout) is set: keys are held back for `editingGraceNs` after it, and
    /// what is held is let go at once. Any thread.
    func setEditing(_ on: Bool) {
        queue.async { [self] in
            guard on != editing else { return }
            editing = on
            if on { editingSince = clock(); performRelease(.editing) }
        }
    }

    /// A Developer run is open (or no longer): keys and the trackpad post nothing while it is, whatever the editing level's age, and what was held
    /// is let go. Any thread.
    func setDeveloperRun(_ on: Bool) {
        queue.async { [self] in
            guard on != developerRun else { return }
            developerRun = on
            if on { performRelease(.developerRun) }
        }
    }

    // MARK: Presses

    func press(source: String, output: PostedOutput, down: Bool) {
        queue.async { [self] in down ? hold(source, output) : release(source) }
    }

    private func hold(_ source: String, _ output: PostedOutput) {
        let rule = Self.rule(ofSource: source)
        if let reason = holdBackReason(rule) {                                                       // a press that cannot be sent is forgotten; so is its release
            if rule == .keys { noteHeldBack(reason) }
            return
        }
        guard sources[source] == nil else { return }
        lastHoldBack = nil
        sources[source] = output
        switch output {
        case .wheel(let step):
            scrollOnce(step)
            wheelTimers[source] = scheduler.after(Self.wheelRepeatDelayNs) { [weak self] in self?.repeatWheel(source, step) }
        case .key(let chord):
            refs[output, default: 0] += 1
            if refs[output] == 1 {
                let route = currentRoute ?? .events
                routes[output] = route
                writeJournal()
                sink(for: route).key(chord, down: true)
            }
        case .mouse(let button):
            refs[output, default: 0] += 1
            if refs[output] == 1 {
                let route = currentRoute ?? .events
                routes[output] = route
                writeJournal()
                sink(for: route).mouseButton(button, down: true)
            }
        }
    }

    private func release(_ source: String) {
        guard let output = sources.removeValue(forKey: source) else { return }
        switch output {
        case .wheel:
            wheelTimers.removeValue(forKey: source)?.cancel()
        case .key, .mouse:
            let left = (refs[output] ?? 1) - 1
            if left > 0 { refs[output] = left; return }
            refs[output] = nil
            let route = routes.removeValue(forKey: output) ?? .events
            if canSend(on: route) { send(up: output, on: route) }
            writeJournal()
        }
    }

    private func send(up output: PostedOutput, on route: OutputRoute) {
        switch output {
        case .key(let chord): sink(for: route).key(chord, down: false)
        case .mouse(let button): sink(for: route).mouseButton(button, down: false)
        case .wheel: break
        }
    }

    private func scrollOnce(_ step: WheelStep) { routeSink.scroll(lines: step == .up ? 1 : -1) }

    private func repeatWheel(_ source: String, _ step: WheelStep) {
        guard sources[source] == .wheel(step) else { return }
        if canPost { scrollOnce(step) }
        wheelTimers[source] = scheduler.every(Self.wheelRepeatEveryNs) { [weak self] in
            guard let self, self.sources[source] == .wheel(step) else { return }
            if self.canPost { self.scrollOnce(step) }
        }
    }

    // MARK: Letting go

    /// Any thread. With `wait`, returns after the key-ups are posted.
    func releaseAll(_ reason: ReleaseReason, wait: Bool = false) {
        if wait { queue.sync { performRelease(reason) } } else { queue.async { [self] in performRelease(reason) } }
    }

    /// The engine is stopping: lets go of everything and posts nothing more. Blocks until done. Any thread but the poster's.
    func shutdown() {
        queue.sync {
            performRelease(.engineStopped)
            stopped = true
            permissionTimer?.cancel(); permissionTimer = nil
            stopPointer()
            testGeneration += 1
        }
    }

    private func performRelease(_ reason: ReleaseReason) {
        // A running test script (`runTestInput`) stops when the Mac sleeps, the engine stops or the permission goes; a new mapping or a controller
        // that goes away does not touch it (it does not use the controller).
        if reason == .sleep || reason == .engineStopped || reason == .permissionLost { testGeneration += 1 }
        // GDHub coming to the front and the editing level are gates of keys; the trackpad's click stays held through them (`PostingRule.trackpad`).
        let keepsTrackpad = reason == .guiInFront || reason == .editing
        let kept = keepsTrackpad ? sources.filter { Self.isTrackpadSource($0.key) } : [:]
        var keptRefs: [PostedOutput: Int] = [:]
        for (_, o) in kept { keptRefs[o, default: 0] += 1 }
        let held = refs.keys.filter { keptRefs[$0] == nil }
        let heldRoutes = routes
        let heldWheels = !wheelTimers.isEmpty
        if !held.isEmpty || !sources.isEmpty || heldWheels {
            Self.log.notice("keys and mouse: letting go of \(held.count) held (\(reason.rawValue, privacy: .public))")
        }
        for (_, t) in wheelTimers { t.cancel() }
        wheelTimers.removeAll()
        sources = kept
        refs = keptRefs
        routes = routes.filter { keptRefs[$0.key] != nil }
        for output in Self.releaseOrder(held) {
            let route = heldRoutes[output] ?? .events
            // Without the permission an event's key-up cannot be posted; the driver's devices need none.
            if route == .driver || (reason != .permissionLost && allowed) { send(up: output, on: route) }
        }
        if !held.isEmpty { writeJournal() }
        carries = (PointerMath.Carry(), PointerMath.Carry())             // the pointer timer stops itself once both sticks are at rest
    }

    /// Mouse buttons first, then keys, so a drag ends before its modifier does.
    private static func releaseOrder(_ held: [PostedOutput]) -> [PostedOutput] {
        held.sorted { a, b in
            func rank(_ o: PostedOutput) -> Int { if case .mouse = o { return 0 }; return 1 }
            return rank(a) < rank(b)
        }
    }

    // MARK: Journal

    private func writeJournal() {
        guard let journal else { return }
        journal.write(refs.keys.map { $0.controlOutput.string }.sorted(), route: routes.values.first ?? currentRoute ?? .events)
    }

    /// At start: what the last run left held on the `events` way is let go with posted key-ups, as today; what it left on the `driver` way is only
    /// cleared (the driver let go when that run's connection went).
    private func replayJournal() {
        guard let journal else { return }
        let (route, left) = journal.read()
        guard !left.isEmpty else { return }
        Self.log.notice("keys and mouse: the last run left \(left.count) held on the \(route.rawValue, privacy: .public) way; letting go")
        if route == .events, allowed {
            for text in left {
                guard let o = ControlOutput(string: text), let p = PostedOutput(o) else { continue }
                send(up: p, on: .events)
            }
        }
        journal.write([], route: .events)
    }

    // MARK: Pointer

    func pointerWake() {
        queue.async { [self] in
            guard pointerTimer == nil, !stopped else { return }
            lastPointerTick = clock()
            carries = (PointerMath.Carry(), PointerMath.Carry())
            displays = sink.displayBounds()
            displaysAt = lastPointerTick
            pointerTimer = scheduler.every(Self.pointerTickNs) { [weak self] in self?.pointerTick() }
        }
    }

    private func stopPointer() {
        pointerTimer?.cancel(); pointerTimer = nil
        carries = (PointerMath.Carry(), PointerMath.Carry())
        pointerInput.clear()
    }

    private func pointerTick() {
        let (a, b) = pointerInput.snapshot()
        guard a.isActive || b.isActive else {
            pointerTimer?.cancel(); pointerTimer = nil
            carries = (PointerMath.Carry(), PointerMath.Carry())
            return
        }
        let now = clock()
        guard now &- lastPointerTick >= PointerMath.minInterval else { return }      // at most one move per 4 ms; the time stays accrued
        let elapsed = min(now &- lastPointerTick, PointerMath.maxStep)
        lastPointerTick = now
        guard canPost else { carries = (PointerMath.Carry(), PointerMath.Carry()); return }
        let seconds = Double(elapsed) / 1e9
        var dx = 0, dy = 0
        if let speed = a.speed {
            let d = PointerMath.step(x: a.x, y: a.y, speed: speed, seconds: seconds, carry: &carries.0)
            dx += d.dx; dy += d.dy
        }
        if let speed = b.speed {
            let d = PointerMath.step(x: b.x, y: b.y, speed: speed, seconds: seconds, carry: &carries.1)
            dx += d.dx; dy += d.dy
        }
        guard dx != 0 || dy != 0 else { return }
        if now &- displaysAt > 1_000_000_000 { displays = sink.displayBounds(); displaysAt = now }
        movePointer(dx: dx, dy: dy)
    }

    /// One move of the pointer by whole pixels, clamped to the displays, as a drag while a mouse button is held.
    private func movePointer(dx: Int, dy: Int) {
        let from = sink.pointerLocation()
        let target = DisplayUnion.clamp(CGPoint(x: from.x + CGFloat(dx), y: from.y + CGFloat(dy)), to: displays)
        routeSink.movePointer(to: target, dx: dx, dy: dy, dragging: draggedButton)
    }

    /// The mouse button a move drags: the lowest-numbered one held.
    private var draggedButton: MouseButton? {
        refs.keys.compactMap { o -> MouseButton? in if case .mouse(let b) = o { return b }; return nil }.min { $0.number < $1.number }
    }

    // MARK: Developer mode's test

    /// What `postTestInput` types: `gdhub`.
    static let testKeys: [UInt16] = [10, 7, 11, 24, 5]         // g d h u b
    static let testDelayNs: UInt64 = 5_000_000_000
    static let testSide = 200
    static let testStepsPerSide = 10

    /// Row 24 (`keys-mouse-reach`): after 5 s, types `gdhub`, moves the pointer in a 200 px square (10 steps a side, deltas set) and right-clicks;
    /// `completion` follows from the poster's queue. Returns the refusal in words when the permission is missing (nothing is scheduled then),
    /// else nil. The test goes through the gates but one: the editing level is set while a Developer run is open, so it does not stop it; GDHub
    /// in front at the 5 s mark does (the keys would go into GDHub). Any thread.
    func runTestInput(completion: @escaping (Bool, String?) -> Void) -> String? {
        runTest(completion: completion, done: "typed gdhub, moved the pointer in a 200 px square, right-clicked") { [self] in
            var steps: [(delay: UInt64, action: () -> Void)] = []
            for usage in Self.testKeys {
                steps.append((60_000_000, { [self] in
                    guard let chord = KeyChord.key(usage) else { return }
                    routeSink.key(chord, down: true); routeSink.key(chord, down: false)
                }))
            }
            let per = Self.testSide / Self.testStepsPerSide
            for (dx, dy) in [(per, 0), (0, per), (-per, 0), (0, -per)] {
                for _ in 0..<Self.testStepsPerSide {
                    steps.append((20_000_000, { [self] in movePointer(dx: dx, dy: dy) }))
                }
            }
            steps.append((100_000_000, { [self] in routeSink.mouseButton(.right, down: true); routeSink.mouseButton(.right, down: false) }))
            return steps
        }
    }

    /// What `postTestKeys` types: HID 0x35, Space, HID 0x64. The two outer keys are the ones whose characters depend on the keyboard type
    /// (ISO or ANSI; `KeyCodes`).
    static let testPositionKeys: [UInt16] = [0x35, 0x2C, 0x64]
    static let testKeyGapNs: UInt64 = 150_000_000
    static let testWheelSteps = 5
    static let testWheelGapNs: UInt64 = 100_000_000

    /// `postTestKeys` (row 24 version 3): after 5 s, types HID 0x35, a space and HID 0x64, with a short gap between key presses. Same gates and
    /// answers as `runTestInput`.
    func runTestKeys(completion: @escaping (Bool, String?) -> Void) -> String? {
        runTest(completion: completion, done: "typed the keys at usage 0x35, a space and usage 0x64") { [self] in
            Self.testPositionKeys.map { usage in
                (Self.testKeyGapNs, { [self] in
                    guard let chord = KeyChord.key(usage) else { return }
                    routeSink.key(chord, down: true); routeSink.key(chord, down: false)
                })
            }
        }
    }

    /// `postTestWheel` (row 24 version 3): after 5 s, turns the wheel 5 steps up (what the Wheel up output sends), 100 ms apart. Same gates and
    /// answers as `runTestInput`.
    func runTestWheel(completion: @escaping (Bool, String?) -> Void) -> String? {
        runTest(completion: completion, done: "turned the wheel \(Self.testWheelSteps) steps up, 100 ms apart") { [self] in
            (0..<Self.testWheelSteps).map { i in
                (i == 0 ? 0 : Self.testWheelGapNs, { [self] in scrollOnce(.up) })
            }
        }
    }

    /// The shared part of the engine's tests: the permission check now, then after 5 s the gates (GDHub in front, no way to send, stopped), then
    /// the steps one after another (each gated again).
    private func runTest(completion: @escaping (Bool, String?) -> Void, done: String,
                         makeSteps: @escaping () -> [(delay: UInt64, action: () -> Void)]) -> String? {
        let fresh = access.isAllowed()
        let mayPost = queue.sync { () -> Bool in
            applyPermission(fresh)
            return currentRoute != nil && !stopped                       // the driver's devices need no permission
        }
        guard mayPost else {
            return "GDHub is not allowed to type and click yet: turn it on in \(PostEventPermission.settingsPath)"
        }
        queue.async { [self] in
            testGeneration += 1
            let generation = testGeneration
            let steps = makeSteps()
            scheduler.after(Self.testDelayNs) { [weak self] in
                guard let self, self.testGeneration == generation else { return completion(false, "stopped before it started") }
                guard self.canPostForTest else {
                    return completion(false, self.guiFront ? "GDHub was in front after the 5 s, so nothing was sent"
                                                           : "GDHub may not type and click now, so nothing was sent")
                }
                self.displays = self.sink.displayBounds()
                self.runTestSteps(steps[...], generation: generation, done: done, completion: completion)
            }
        }
        return nil
    }

    private var canPostForTest: Bool { currentRoute != nil && !guiFront && !stopped }

    /// Developer mode's stuck-key measurement: holds F18 (HID 0x6D) for `seconds` through the way keys go out now, then lets go. Another call while
    /// it is held starts the count again. nil: taken; else the refusal in words. Any thread but the poster's.
    func holdTestKey(seconds: Double) -> String? {
        let heldFor = min(max(seconds, 1), 120)
        guard let chord = KeyChord.key(Self.testHeldUsage) else { return "the test key is not in the key table" }
        let refusal: String? = queue.sync {
            guard canPost else {
                return guiFront ? "GDHub is in front, so nothing is sent"
                                : "GDHub may not send keys now: turn it on in \(PostEventPermission.settingsPath), or wait for the driver's keyboard"
            }
            hold(Self.testHeldSource, .key(chord))
            testKeyGeneration += 1
            let generation = testKeyGeneration
            scheduler.after(UInt64(heldFor * 1e9)) { [weak self] in
                guard let self, self.testKeyGeneration == generation else { return }
                self.release(Self.testHeldSource)
            }
            return nil
        }
        return refusal
    }

    static let testHeldUsage: UInt16 = 0x6D               // F18
    private static let testHeldSource = "developer.holdTestKey"

    private func runTestSteps(_ steps: ArraySlice<(delay: UInt64, action: () -> Void)>, generation: Int, done: String,
                              completion: @escaping (Bool, String?) -> Void) {
        guard let first = steps.first else { return completion(true, done) }
        scheduler.after(first.delay) { [weak self] in
            guard let self, self.testGeneration == generation, self.canPostForTest else {
                return completion(false, "stopped part way: GDHub was let go of everything")
            }
            first.action()
            self.runTestSteps(steps.dropFirst(), generation: generation, done: done, completion: completion)
        }
    }
}

// MARK: - The touchpad as a trackpad (docs/plans/omega-plan.md, O7d)

/// The trackpad's mouse output goes the same way out as every other key and mouse output (the driver's mouse, or events with macOS's permission), under
/// its own rule (`PostingRule.trackpad`): it works with GDHub in front and while Mapping or Profiles is open, and posts nothing with no way out, with the
/// engine stopped, or in a Developer run. A click held is a source like a control's, so a pointer move while it is down is a drag, and it is let go
/// with the rest (`releaseAll`) but not by GDHub coming to the front or the editing level.
extension OutputPoster: TrackpadPosting {
    /// The source names of the trackpad's clicks (a press of the pad, and a tap).
    static let trackpadClickSource = "touchpad.trackpad.click"
    static let trackpadTapSource = "touchpad.trackpad.tap"

    func trackpadMove(dx: Int, dy: Int) {
        queue.async { [self] in
            guard dx != 0 || dy != 0, mayPost(.trackpad) else { return }
            let now = clock()
            if displays.isEmpty || now &- displaysAt > 1_000_000_000 { displays = sink.displayBounds(); displaysAt = now }
            movePointer(dx: dx, dy: dy)
        }
    }

    func trackpadButton(_ button: MouseButton, down: Bool) {
        press(source: Self.trackpadClickSource, output: .mouse(button), down: down)
    }

    func trackpadTap(_ button: MouseButton) {
        queue.async { [self] in
            guard mayPost(.trackpad), sources[Self.trackpadTapSource] == nil else { return }
            hold(Self.trackpadTapSource, .mouse(button))
            scheduler.after(TrackpadTuning.tapHoldNs) { [weak self] in self?.release(Self.trackpadTapSource) }
        }
    }

    func trackpadScroll(dx: Int, dy: Int, phase: ScrollPhase) {
        queue.async { [self] in
            guard mayPost(.trackpad) else { return }
            routeSink.scroll(contentDX: dx, contentDY: dy, phase: phase)
        }
    }
}
