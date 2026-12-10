import Foundation
import IOKit
import IOKit.hid
import IOKit.hidsystem
import os

/// The HID calls `KeyMute` makes, behind a protocol so the logic is tested on a fake system. Services are named by their registry entry ID.
/// Every call is scoped by a `KeyMute.Match`: vendor, product AND the usage pair, never the vendor alone.
protocol KeyServiceAccess: AnyObject {
    /// Registry IDs of the services whose VendorID, ProductID, PrimaryUsagePage and PrimaryUsage all equal `match`'s.
    func matchingServiceIDs(_ match: KeyMute.Match) -> [UInt64]
    /// The service's `UserKeyMapping` property as it reads now; nil when unset.
    func userKeyMapping(of id: UInt64) -> [[String: NSNumber]]?
    /// Sets `UserKeyMapping` on that one service. False when the system refused.
    func setUserKeyMapping(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool
}

/// Switches off the digits a controller's G-keys type, while GDHub maps that G-key (docs/plans/omega-plan.md V3.3, "KeyMute"; the owner's
/// answer to V3-Q6: "a digit is switched off only while GDHub maps that G-key", as the Envision's G2-G4 follow "if mapped, it means it is mapped").
///
/// The G-keys of the Omega's receiver arrive as keys on its HID keyboard interface (page 1, usage 6). The per-service property
/// `UserKeyMapping` on that one service maps their usages to 0, so macOS no longer types the digit. A type of its own, beside an unchanged
/// `ConsumerKeyMute` (the Envision's volume keys): the same property written the same way, with no code shared between the two.
///
/// The rules, all of V3.3:
/// - **Which usages:** only those of the G-keys GDHub binds in the controller's active profile (`usages(for:sources:)`, page 7 for the digit and
///   the factory Consumer usage of a bound G2 or G4), and (docs/plans/omega-plan.md, O7b) those of the learned controls it binds there (`learned`:
///   page 7, the key GDHub learned for the control; any pick, Nothing included, binds it; "As the controller sends it" does not), in
///   `ConsumerKeyMute`'s `(page << 32) | usage` form.
/// - **Armed only while** the key-list reader and the Xbox-protocol reader are open and receiving (`setArmed`): cleared when either closes, so
///   the owner never loses a digit with nothing in its place.
/// - **Never mid-press:** a set or a clear waits until no G-key usage is held (`setHeld`); a wait longer than `releaseWaitLimit` is logged once
///   and goes on waiting, so no digit sticks down or loses its key-up.
/// - **Cleared on every way out:** `stop()` clears (at the latest after `stopReleaseWait`), and with the controller disabled `clearLeftover`
///   runs it once with an empty set, which clears what a crashed engine left.
/// - **Its match** always carries VendorID, ProductID and the usage pair (page and usage of the keyboard interface), from the description.
/// - **Only its own usages are touched:** an entry of the service's mapping that is not a G-key usage is read and written back as it was.
///
/// Threading: the object owns one serial utility queue and every IOKit call runs there. The callers (the engine's frame queue) only enqueue.
/// `stop()` waits for the clear, at most `stopWait`, and must not be called on the frame queue.
final class KeyMute: @unchecked Sendable {
    static let log = Logger(subsystem: GDHubID.subsystem, category: "key-mute")

    /// The service the mapping goes on: all four numbers are compared, so the owner's own keyboard, another device of the same maker and the
    /// receiver's other interfaces are never matched.
    struct Match: Equatable, Sendable {
        var vendorID: Int
        var productID: Int
        var usagePage: Int
        var usage: Int

        /// True only when every one of the four equals.
        func accepts(vendorID v: Int?, productID p: Int?, usagePage g: Int?, usage u: Int?) -> Bool {
            v == vendorID && p == productID && g == usagePage && u == usage
        }
    }

    static let propertyName = "UserKeyMapping"
    static let srcKey = "HIDKeyboardModifierMappingSrc"
    static let dstKey = "HIDKeyboardModifierMappingDst"
    /// Delays (seconds) of the applies that follow a service appearing or the readers opening: the HID event service registers a moment later.
    static let appearDelays: [TimeInterval] = [0, 0.1, 0.3, 1.0]
    /// How long a change waits for a held G-key before it says so in the log (it goes on waiting).
    static let releaseWaitLimit: TimeInterval = 2.0
    /// The longest `stop()` waits for a held G-key to be let go before it clears anyway (the process is on its way out).
    static let stopReleaseWait: TimeInterval = 0.4
    static let stopWait: TimeInterval = 1.0

    // MARK: Pure parts

    /// The match of a described controller: the identity of the role the engine reads (vendor, product) with the keyboard interface's usage pair.
    /// nil when the description reads nothing.
    static func match(for description: DeviceDescription) -> Match? {
        guard let read = description.engineRead, let identity = description.identities.first(where: { $0.role == read.role }) else { return nil }
        return Match(vendorID: identity.vendorId, productID: identity.productId, usagePage: read.keyList.usagePage, usage: read.keyList.usage)
    }

    /// `(page << 32) | usage`, `ConsumerKeyMute`'s form.
    static func usage(of source: GKeySource) -> UInt64 { (UInt64(source.page) << 32) | UInt64(source.usage) }

    /// Every usage a G-key can arrive as (the universe `KeyMute` ever writes).
    static func allUsages(of sources: [GKeySource]) -> Set<UInt64> { Set(sources.map(usage(of:))) }

    /// The usages to switch off: those of the G-keys whose control the mapping binds (`isBound`: a pick in Base or in any Button Shifter layer that has a
    /// shifter, Nothing included; the engine types the key itself where a layer leaves it "as sent"), and those of the learned controls it binds
    /// (`learned`: each control with the page 7 usage of its key). An unbound control keeps typing its key.
    static func usages(for mapping: ControlMapping, sources: [GKeySource], learned: [(control: String, usage: Int)] = []) -> Set<UInt64> {
        Set(sources.filter { mapping.isBound("g\($0.gKey)") }.map(usage(of:)))
            .union(learned.filter { mapping.isBound($0.control) }.map { learnedUsage($0.usage) })
    }

    /// Every usage a learned key can make this object write (and take off again): each learned control's key, and every G-key's source now (a key
    /// learned for a G-key, O7n, is one of those). What `start` and `setBound` are told as `owning`.
    static func owning(plan: LearnedKeyPlan, sources: [GKeySource]) -> Set<UInt64> {
        Set(plan.usages.map(learnedUsage)).union(allUsages(of: sources))
    }

    /// A learned control's key as `(7 << 32) | usage`.
    static func learnedUsage(_ usage: Int) -> UInt64 { (UInt64(0x07) << 32) | UInt64(usage) }

    /// The property value for `usages`: one `{Src: usage, Dst: 0}` entry per usage, sorted (deterministic), Int64 numbers (the form the Envision's
    /// volume keys use too; a test says the two agree).
    static func pairs(for usages: Set<UInt64>) -> [[String: NSNumber]] {
        usages.sorted().map { [srcKey: NSNumber(value: Int64(bitPattern: $0)), dstKey: NSNumber(value: Int64(0))] }
    }

    /// True when a read-back holds exactly the entries that were set (order does not matter; nil reads as empty).
    static func readBack(_ back: [[String: NSNumber]]?, matches pairs: [[String: NSNumber]]) -> Bool {
        func key(_ d: [String: NSNumber]) -> String { "\(d[srcKey]?.int64Value ?? -1)>\(d[dstKey]?.int64Value ?? -1)" }
        return Set((back ?? []).map(key)) == Set(pairs.map(key)) && (back ?? []).count == pairs.count
    }

    static func source(of entry: [String: NSNumber]) -> UInt64? {
        entry[srcKey].map { UInt64(bitPattern: $0.int64Value) }
    }

    /// What goes on the service: the entries of `current` that are not a usage of ours, as they were, then ours for `want`.
    static func merged(current: [[String: NSNumber]]?, want: Set<UInt64>, ours: Set<UInt64>) -> [[String: NSNumber]] {
        let foreign = (current ?? []).filter { entry in source(of: entry).map { !ours.contains($0) } ?? true }
        return foreign + pairs(for: want)
    }

    // MARK: State (queue-confined except `queue`, `heldNow` and the dependencies)

    private let queue = DispatchQueue(label: "\(GDHubID.subsystem).key-mute", qos: .utility)
    private static let onQueue = DispatchSpecificKey<Void>()
    private let match: Match
    /// Every usage this object may write: the G-keys', and the learned controls' (each one it was told of, kept even when the key is learned for
    /// another control, so the entry it wrote is taken off again and never left as a foreign one).
    private var ours: Set<UInt64>
    private let access: KeyServiceAccess
    private let watcher: KeyServiceWatcher?
    private let clock: () -> Date
    private var running = false
    private var armed = false
    private var bound = Set<UInt64>()                       // what GDHub binds now
    private var probe = Set<UInt64>()                       // what a Developer check asks for, armed or not
    private var applied: [UInt64: Set<UInt64>] = [:]        // per service: our usages last written (or found already right)
    private var waitingSince: Date?
    private var waitLogged = false
    private var failed = false
    /// A G-key usage is down (any thread: `stop()` reads it off the queue).
    private let heldNow = Locked(false)

    /// `watcher` nil: no IOKit notification (tests).
    init(match: Match, sources: [GKeySource], access: KeyServiceAccess = HIDKeyServiceAccess(), watcher: KeyServiceWatcher? = nil,
         clock: @escaping () -> Date = Date.init) {
        self.match = match
        self.ours = Self.allUsages(of: sources)
        self.access = access
        self.watcher = watcher
        self.clock = clock
        queue.setSpecific(key: Self.onQueue, value: ())
    }

    /// A G-key usage is down right now (any thread).
    var isHeld: Bool { heldNow.get() }

    /// What the property carries now: the bound usages while armed, and the probe's.
    private var effective: Set<UInt64> { (armed ? bound : []).union(probe) }

    // MARK: Inputs (any thread; each only enqueues)

    /// Begins: `bound` is what GDHub binds now. Nothing is written until `setArmed(true)` (or a probe).
    func start(bound: Set<UInt64>, owning: Set<UInt64> = []) {
        queue.async { [self] in
            guard !running else { return }
            running = true
            ours.formUnion(owning); ours.formUnion(bound)
            self.bound = bound
            watcher?.start(on: queue) { [weak self] in self?.scheduleApplies(reason: "service appeared", forget: false) }
            if armed { scheduleApplies(reason: "start, armed", forget: false) } else { reconcile(reason: "start") }
        }
    }

    /// The active profile or a binding changed. `owning`: every usage a learned control has now (they are ours to write and to take off again
    /// whether or not bound).
    func setBound(_ usages: Set<UInt64>, owning: Set<UInt64> = []) {
        queue.async { [self] in
            guard running else { return }
            ours.formUnion(owning); ours.formUnion(usages)
            guard usages != bound else { return }
            bound = usages
            reconcile(reason: "binding changed")
        }
    }

    /// Both readers are open and receiving (true), or one of them is not (false).
    func setArmed(_ on: Bool) {
        queue.async { [self] in
            guard on != armed else { return }
            armed = on                                       // kept even before `start` (a reader can open first): `start` applies it
            guard running else { return }
            if on { scheduleApplies(reason: "armed", forget: false) } else { reconcile(reason: "disarmed") }
        }
    }

    /// A G-key usage went down (true) or none is down any more (false). The state is kept at once (`stop()` reads it); a release is what a
    /// waiting change is made on.
    func setHeld(_ down: Bool) {
        heldNow.update { $0 = down }
        queue.async { [self] in
            guard running, !down else { return }
            reconcile(reason: "G-key released")
        }
    }

    /// A Developer check (P2) asks for these usages whatever the readers do (a listening row takes the Xbox interface from the reader, which
    /// disarms it). The same rules: never mid-press, only these usages. Empty clears it.
    func setProbe(_ usages: Set<UInt64>) {
        queue.async { [self] in
            guard running, usages != probe else { return }
            probe = usages
            reconcile(reason: usages.isEmpty ? "probe cleared" : "probe set")
        }
    }

    /// After system wake: applies again on every matching service, with the retries a new service gets.
    func didWake() {
        queue.async { [self] in
            guard running else { return }
            scheduleApplies(reason: "wake", forget: true)
        }
    }

    /// Returns when everything enqueued so far has run (tests).
    func waitUntilIdle() { queue.sync {} }

    /// The usages written on every service now, for the status and the tests (sorted union).
    var appliedNow: Set<UInt64> { queue.sync { applied.values.reduce(into: Set<UInt64>()) { $0.formUnion($1) } } }

    /// Clears what this object set (our usages only), then stops watching. If a G-key is held it waits for the release, at most
    /// `stopReleaseWait`, then clears anyway. Waits at most `stopWait` in all. Not for the frame queue.
    func stop() {
        let deadline = Date().addingTimeInterval(Self.stopReleaseWait)
        while heldNow.get(), Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        let work = { [self] in
            guard running else { return }
            running = false
            watcher?.stop()
            armed = false
            bound = []
            probe = []
            if heldNow.get() { Self.log.error("stop: a G-key is still held; clearing anyway (the engine is leaving)") }
            apply(want: [], reason: "stop", ignoreHeld: true)
            applied = [:]
        }
        if DispatchQueue.getSpecific(key: Self.onQueue) != nil { work(); return }
        let done = DispatchSemaphore(value: 0)
        queue.async { work(); done.signal() }
        if done.wait(timeout: .now() + Self.stopWait) == .timedOut {
            Self.log.error("stop: the clear did not finish within \(Self.stopWait, privacy: .public) s")
        }
    }

    /// With the controller disabled: clears what a crashed engine left on its keyboard service (once, with the usual retries for a service that
    /// registers late), then stops. Returns at once; `completion` runs when it is over.
    func clearLeftover(owning: Set<UInt64> = [], completion: (@Sendable () -> Void)? = nil) {
        start(bound: [], owning: owning)
        queue.asyncAfter(deadline: .now() + (Self.appearDelays.last ?? 0) + 0.5) { [self] in
            running = false
            watcher?.stop()
            completion?()
        }
    }

    // MARK: On the queue

    private func scheduleApplies(reason: String, forget: Bool) {
        if forget { applied = [:] }
        for delay in Self.appearDelays {
            if delay == 0 { reconcile(reason: reason); continue }
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.running else { return }
                self.reconcile(reason: reason)
            }
        }
    }

    private func reconcile(reason: String) {
        apply(want: effective, reason: reason, ignoreHeld: false)
    }

    private func apply(want: Set<UInt64>, reason: String, ignoreHeld: Bool) {
        let ids = access.matchingServiceIDs(match)
        applied = applied.filter { ids.contains($0.key) }              // a service that went away is forgotten: a new one is new
        guard !ids.isEmpty else {
            Self.log.debug("no receiver keyboard service (\(reason, privacy: .public)); waiting for it")
            return
        }
        let text = want.sorted().map { "0x" + String($0, radix: 16, uppercase: true) }.joined(separator: ",")
        var anyFailed = false
        for id in ids where applied[id] != want {
            let current = access.userKeyMapping(of: id)
            let next = Self.merged(current: current, want: want, ours: ours)
            if Self.readBack(current, matches: next) { applied[id] = want; continue }       // already what it should be: no write
            if !ignoreHeld, heldNow.get() { waitForRelease(reason: reason); return }                      // never mid-press
            guard access.setUserKeyMapping(next, on: id) else {
                Self.log.error("SetProperty(UserKeyMapping) was refused on service \(id) (\(reason, privacy: .public)); retrying at the next trigger")
                anyFailed = true
                continue
            }
            applied[id] = want
            let matches = Self.readBack(access.userKeyMapping(of: id), matches: next)
            Self.log.notice("service \(id): switched off [\(text, privacy: .public)] (\(reason, privacy: .public)); read-back \(matches ? "matches" : "DIFFERS", privacy: .public)")
        }
        failed = anyFailed
        waitingSince = nil
        waitLogged = false
    }

    /// A change is due and a G-key is held: it is made when the key is let go (`setHeld(false)`). After `releaseWaitLimit` this says so once.
    private func waitForRelease(reason: String) {
        if waitingSince == nil {
            waitingSince = clock()
            Self.log.notice("a G-key is held; the change (\(reason, privacy: .public)) waits for its release")
            queue.asyncAfter(deadline: .now() + Self.releaseWaitLimit) { [weak self] in
                guard let self, self.running, !self.waitLogged, self.waitingSince != nil, self.heldNow.get() else { return }
                self.waitLogged = true
                Self.log.error("a G-key has been held for \(Self.releaseWaitLimit, privacy: .public) s; the change still waits for its release")
            }
        }
    }
}

// MARK: Real HID calls

/// The real calls: an event-system simple client, its service list, `IOHIDServiceClientCopyProperty` / `SetProperty`. Used on `KeyMute`'s queue
/// only. Matches a service by all four numbers of the `Match` and never touches any other service. The one file (with `ConsumerKeyMute.swift`)
/// that sets the property, and only ever on one named service.
final class HIDKeyServiceAccess: KeyServiceAccess, @unchecked Sendable {
    private var client: IOHIDEventSystemClient?

    private func number(_ s: IOHIDServiceClient, _ key: String) -> Int? {
        (IOHIDServiceClientCopyProperty(s, key as CFString) as? NSNumber)?.intValue
    }

    private func registryID(_ s: IOHIDServiceClient) -> UInt64? {
        (IOHIDServiceClientGetRegistryID(s) as? NSNumber)?.uint64Value
    }

    /// A fresh client each call: a simple client that is not scheduled keeps the service list it had when it was created. The newest client is
    /// kept so the services it returned stay valid until the next call.
    private func matching(_ match: KeyMute.Match) -> [(id: UInt64, service: IOHIDServiceClient)] {
        client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let client else { return [] }
        let all = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        return all.compactMap { s in
            guard match.accepts(vendorID: number(s, "VendorID"), productID: number(s, "ProductID"),
                                usagePage: number(s, "PrimaryUsagePage"), usage: number(s, "PrimaryUsage")),
                  let id = registryID(s) else { return nil }
            return (id, s)
        }
    }

    private var lastMatch: KeyMute.Match?

    func matchingServiceIDs(_ match: KeyMute.Match) -> [UInt64] {
        lastMatch = match
        return matching(match).map(\.id)
    }

    func userKeyMapping(of id: UInt64) -> [[String: NSNumber]]? {
        guard let match = lastMatch, let s = matching(match).first(where: { $0.id == id })?.service,
              let raw = IOHIDServiceClientCopyProperty(s, KeyMute.propertyName as CFString) as? [[String: Any]]
        else { return nil }
        return raw.map { entry in entry.compactMapValues { value in value as? NSNumber } }
    }

    func setUserKeyMapping(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool {
        guard let match = lastMatch, let service = matching(match).first(where: { $0.id == id })?.service else { return false }
        return IOHIDServiceClientSetProperty(service, KeyMute.propertyName as CFString, pairs as CFArray)
    }
}

// MARK: Service arrival

/// Calls `onAppear` (on the given queue) when an HID device of the receiver's keyboard interface appears (match: vendor, product and usage
/// pair). The HID event service that carries `UserKeyMapping` registers a moment after the device, which is why `KeyMute` retries.
final class KeyServiceWatcher: @unchecked Sendable {
    private let match: KeyMute.Match
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = 0
    private var onAppear: (() -> Void)?

    init(match: KeyMute.Match) { self.match = match }

    func start(on queue: DispatchQueue, onAppear: @escaping () -> Void) {
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        guard let dict = IOServiceMatching("IOHIDDevice") as NSMutableDictionary? else { IONotificationPortDestroy(p); return }
        dict["IOPropertyMatch"] = ["VendorID": match.vendorID, "ProductID": match.productID,
                                   "PrimaryUsagePage": match.usagePage, "PrimaryUsage": match.usage]
        self.onAppear = onAppear
        port = p
        IONotificationPortSetDispatchQueue(p, queue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let kr = IOServiceAddMatchingNotification(p, kIOFirstMatchNotification, dict as CFDictionary, { ref, iter in
            Unmanaged<KeyServiceWatcher>.fromOpaque(ref!).takeUnretainedValue().drain(iter, notify: true)
        }, refcon, &iterator)
        guard kr == KERN_SUCCESS else {
            KeyMute.log.error("service watcher: IOServiceAddMatchingNotification failed (\(kr))")
            stop()
            return
        }
        drain(iterator, notify: false)               // arming: the devices already there are handled by the start apply
    }

    func stop() {
        if iterator != 0 { IOObjectRelease(iterator); iterator = 0 }
        if let p = port { IONotificationPortSetDispatchQueue(p, nil); IONotificationPortDestroy(p); port = nil }
        onAppear = nil
    }

    /// Always drains completely (an undrained iterator stops notifying).
    private func drain(_ iter: io_iterator_t, notify: Bool) {
        var any = false
        while case let svc = IOIteratorNext(iter), svc != 0 { IOObjectRelease(svc); any = true }
        if any && notify { onAppear?() }
    }
}
