import Foundation
import IOKit
import IOKit.hid
import IOKit.hidsystem
import os

/// The HID calls `ConsumerKeyMute` makes, behind a protocol so the logic is testable with a fake. Services are named by
/// their registry entry ID. Only services of the wireless receiver's Consumer Control interface are ever listed.
protocol ConsumerServiceAccess: AnyObject {
    /// Registry IDs of the services that match VendorID 0x1B1C, ProductID 0x3A08 and PrimaryUsagePage 0x0C exactly.
    func matchingServiceIDs() -> [UInt64]
    /// The service's `UserKeyMapping` property as it reads now; nil when unset.
    func userKeyMapping(of id: UInt64) -> [[String: NSNumber]]?
    /// Sets `UserKeyMapping` on that one service. False when the system refused.
    func setUserKeyMapping(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool
    /// The fast path (the temporary silence of the profile switching): sets the property on the service as it was found by the last listing,
    /// without listing again. False when that service is not known or the system refused; the caller then takes the full path.
    func setUserKeyMappingKnown(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool
}

extension ConsumerServiceAccess {
    /// An access that keeps no list of services has no fast path.
    func setUserKeyMappingKnown(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool { false }
}

/// Switches off the volume function of a remapped G2 / G3 / G4 (remap plan, "Volume off for a mapped G2-G4").
///
/// The keys also send volume-down / volume-up / mute as HID Consumer keys on a separate HID service of the wireless
/// receiver. The per-service property `UserKeyMapping` on that one service maps those usages to 0 (an empty array
/// restores everything). No driver change, no seize, no entitlement.
///
/// Threading: the object owns one serial utility queue and every IOKit call runs there. The frame queue never calls in
/// synchronously (`start`, `update` and `didWake` only enqueue). `stop()` waits for the clear, at most one second, and must
/// not be called on the frame queue.
///
/// **The temporary silence** (`setTemporary`, docs/plans/app-profiles-plan.md, "P5"): while Profile is held, G2-G4's media keys are switched
/// off whatever the mapping says, so Profile + G2 does not change the volume. What is written is the mapping's set together with it. It has a
/// fast path: a higher priority on the queue, the service the last full apply found, no listing and no read-back (a key press is waiting on it).
/// Anything the fast path cannot do (no service known, a refusal) is done by the full apply. A new object starts with nothing applied, so an
/// engine that came back after a crash writes its first full set over whatever the dead one left.
///
/// **The silence lingers**: the end of the temporary silence is written `linger` seconds (150 ms) after it was asked for, on the same queue. The
/// controller's own volume report lags its buttons by up to about 105 ms (measured 2026-12-01 on the recorded combos), so a quick combo's press
/// or release would otherwise land after the silence had ended and move the volume. Asking for the silence again inside that time cancels the
/// pending end (a generation counter), so a second combo in quick succession never sees a gap. Switching it on is never delayed. `stop()`
/// clears at once and a pending end that comes after it does nothing.
///
/// One writer: the engine process in engine mode; the GUI only in in-app mode. A process that is not the writer must not
/// create or start one of these: a stopped or never-started object neither sets nor clears.
final class ConsumerKeyMute: @unchecked Sendable {
    static let log = Logger(subsystem: GDHubID.subsystem, category: "volume-keys")

    static let vendorID = 0x1B1C
    static let productID = 0x3A08
    static let usagePage = 0x0C
    static let propertyName = "UserKeyMapping"
    /// Consumer-page usages (page 0x0C in the high half) of the keys G2-G4 send: volume down, volume up, mute.
    static let usageByControl: [String: UInt64] = ["g2": 0xC_0000_00EA, "g3": 0xC_0000_00E9, "g4": 0xC_0000_00E2]
    /// The usages the temporary silence of the profile switching turns off: G2-G4's volume down, volume up and mute (the same three keys the
    /// mapping's set can hold).
    static let holdSilenced: Set<UInt64> = Set(usageByControl.values)
    /// Delays (seconds) of the applies that follow a service appearing: its HID event service registers a moment later.
    static let appearDelays: [TimeInterval] = [0, 0.1, 0.3, 1.0]
    static let stopWait: TimeInterval = 1.0

    // MARK: Pure parts

    /// The usages to switch off: those of G2-G4 whose effective output is anything other than the built-in function.
    static func desired(for mapping: ControlMapping) -> Set<UInt64> {
        var out = Set<UInt64>()
        for (id, usage) in usageByControl where mapping.effectiveOutput(id) != .builtIn { out.insert(usage) }
        return out
    }

    /// The property value: one `{Src: usage, Dst: 0}` entry per usage, sorted by usage (deterministic), Int64 numbers.
    static func pairs(for usages: Set<UInt64>) -> [[String: NSNumber]] {
        usages.sorted().map { [
            "HIDKeyboardModifierMappingSrc": NSNumber(value: Int64(bitPattern: $0)),
            "HIDKeyboardModifierMappingDst": NSNumber(value: Int64(0)),
        ] }
    }

    /// True when a read-back holds exactly the entries that were set (order does not matter; nil reads as empty).
    static func readBack(_ back: [[String: NSNumber]]?, matches pairs: [[String: NSNumber]]) -> Bool {
        func key(_ d: [String: NSNumber]) -> String {
            "\(d["HIDKeyboardModifierMappingSrc"]?.int64Value ?? -1)>\(d["HIDKeyboardModifierMappingDst"]?.int64Value ?? -1)"
        }
        return Set((back ?? []).map(key)) == Set(pairs.map(key)) && (back ?? []).count == pairs.count
    }

    // MARK: State (queue-confined except `queue` and the dependencies)

    private let queue = DispatchQueue(label: "\(GDHubID.subsystem).volume-keys", qos: .utility)
    private static let onQueue = DispatchSpecificKey<Void>()
    private let access: ConsumerServiceAccess
    private let watcher: ConsumerServiceWatcher?
    private var running = false
    private var desired = Set<UInt64>()                   // what the mapping switches off
    private var temporary = Set<UInt64>()                 // what the held Profile switches off as well
    private var effective: Set<UInt64> { desired.union(temporary) }
    private var applied: [UInt64: Set<UInt64>] = [:]       // per service: the set last written (or found already right)
    private var failed = false                             // the last apply had a refused set: any trigger retries it
    private var clearGeneration = 0                        // bumped by every `setTemporary` and by `stop`: a pending delayed clear acts only if it still matches
    private let linger: TimeInterval

    /// `watcher` nil: no IOKit notification (tests). `linger`: how long the end of the temporary silence is held back (see the type's comment);
    /// 0 or less ends it at once.
    init(access: ConsumerServiceAccess = HIDConsumerServiceAccess(), watcher: ConsumerServiceWatcher? = ConsumerServiceWatcher(),
         linger: TimeInterval = 0.15) {
        self.access = access
        self.watcher = watcher
        self.linger = linger
        queue.setSpecific(key: Self.onQueue, value: ())
    }

    /// Starts watching for the service and applies the mapping's set. Safe from any thread; returns at once.
    func start(mapping: ControlMapping) {
        queue.async { [self] in
            guard !running else { return }
            running = true
            desired = Self.desired(for: mapping)
            watcher?.start(on: queue) { [weak self] in self?.scheduleApplies(reason: "service appeared", forget: false) }
            apply(reason: "start")
        }
    }

    /// A new mapping: applies when the set of keys to switch off changed (or an earlier set was refused). Returns at once.
    func update(_ mapping: ControlMapping) {
        queue.async { [self] in
            guard running else { return }
            let d = Self.desired(for: mapping)
            guard d != desired || failed else { return }
            desired = d
            apply(reason: "mapping changed")
        }
    }

    /// The held Profile's silence: `usages` (normally `holdSilenced`, or empty to end it) are switched off in addition to the mapping's set. Returns
    /// at once; the work runs on the fast path (see the type's comment). Ignored before `start` and after `stop`. A non-empty set is applied at
    /// once; an empty one (the end) is applied `linger` seconds later unless a non-empty set is asked for first.
    func setTemporary(_ usages: Set<UInt64>) {
        queue.async(qos: .userInteractive, flags: .enforceQoS) { [self] in
            guard running else { return }
            clearGeneration &+= 1                                    // any clear still waiting is out of date
            guard usages != temporary else { return }
            if usages.isEmpty && linger > 0 {
                let generation = clearGeneration
                queue.asyncAfter(deadline: .now() + linger) { [weak self] in
                    guard let self, self.running, self.clearGeneration == generation, !self.temporary.isEmpty else { return }
                    self.temporary = []
                    self.applyKnown()
                }
                return
            }
            temporary = usages
            applyKnown()
        }
    }

    /// After system wake: applies again on every matching service, with the retries a new service gets. Returns at once.
    func didWake() {
        queue.async { [self] in
            guard running else { return }
            scheduleApplies(reason: "wake", forget: true)
        }
    }

    /// The receiver's consumer service appeared (the watcher calls this on the queue; tests call it from outside).
    func serviceAppeared() {
        queue.async { [self] in
            guard running else { return }
            scheduleApplies(reason: "service appeared", forget: false)
        }
    }

    /// Returns when everything enqueued so far has run (tests).
    func waitUntilIdle() { queue.sync {} }

    /// Clears what this object set (an empty array on those services), then stops watching. Waits at most one second.
    /// Not for the frame queue.
    func stop() {
        let work = { [self] in
            guard running else { return }
            running = false
            clearGeneration &+= 1                                    // a clear that is still waiting must not run after this
            watcher?.stop()
            for id in access.matchingServiceIDs() where !(applied[id] ?? []).isEmpty {
                let ok = access.setUserKeyMapping([], on: id)
                if ok { Self.log.notice("cleared on service \(id) (stop)") }
                else { Self.log.error("clearing on service \(id) was refused (stop)") }
            }
            applied = [:]
            temporary = []
            failed = false
        }
        if DispatchQueue.getSpecific(key: Self.onQueue) != nil { work(); return }
        let done = DispatchSemaphore(value: 0)
        queue.async { work(); done.signal() }
        if done.wait(timeout: .now() + Self.stopWait) == .timedOut {
            Self.log.error("stop: the clear did not finish within \(Self.stopWait, privacy: .public) s")
        }
    }

    // MARK: On the queue

    private func scheduleApplies(reason: String, forget: Bool) {
        if forget { applied = [:] }
        for delay in Self.appearDelays {
            if delay == 0 { apply(reason: reason); continue }                // already on the queue
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.running else { return }
                self.apply(reason: reason)
            }
        }
    }

    /// The fast path of `setTemporary`: the services the last apply wrote to get the new set at once, with no listing and no read-back. With no
    /// known service, or when one refuses, the full apply takes over.
    private func applyKnown() {
        let want = effective
        guard !applied.isEmpty else { apply(reason: "temporary set"); return }
        let pairs = Self.pairs(for: want)
        var slow = false
        for id in applied.keys.sorted() where applied[id] != want {
            if access.setUserKeyMappingKnown(pairs, on: id) { applied[id] = want } else { slow = true }
        }
        if slow { apply(reason: "temporary set") }
    }

    private func apply(reason: String) {
        let desired = effective                                      // the mapping's set and the held Profile's
        let ids = access.matchingServiceIDs()
        applied = applied.filter { ids.contains($0.key) }          // a service that went away is forgotten: a new one is new
        guard !ids.isEmpty else {
            Self.log.debug("no receiver consumer service (\(reason, privacy: .public)); waiting for it")
            return
        }
        let pairs = Self.pairs(for: desired)
        let text = desired.sorted().map { "0x" + String($0, radix: 16, uppercase: true) }.joined(separator: ",")
        var anyFailed = false
        for id in ids where applied[id] != desired {
            // Nothing to switch off and nothing left over from an earlier writer: do not touch the service.
            if desired.isEmpty, Self.readBack(access.userKeyMapping(of: id), matches: []) { applied[id] = []; continue }
            guard access.setUserKeyMapping(pairs, on: id) else {
                Self.log.error("SetProperty(UserKeyMapping) was refused on service \(id) (\(reason, privacy: .public)); retrying at the next trigger")
                anyFailed = true
                continue
            }
            applied[id] = desired
            let matches = Self.readBack(access.userKeyMapping(of: id), matches: pairs)
            Self.log.notice("service \(id): switched off [\(text, privacy: .public)] (\(reason, privacy: .public)); read-back \(matches ? "matches" : "DIFFERS", privacy: .public)")
        }
        failed = anyFailed
    }
}

// MARK: Real HID calls

/// The real calls: an event-system simple client, its service list, `IOHIDServiceClientCopyProperty` / `SetProperty`. Used on
/// `ConsumerKeyMute`'s queue only. Matches the receiver's Consumer service exactly and never touches any other service.
final class HIDConsumerServiceAccess: ConsumerServiceAccess, @unchecked Sendable {
    private var client: IOHIDEventSystemClient?
    /// The services the last listing found, kept for the fast path (they stay valid until the next listing replaces `client`).
    private var known: [UInt64: IOHIDServiceClient] = [:]

    private func number(_ s: IOHIDServiceClient, _ key: String) -> Int? {
        (IOHIDServiceClientCopyProperty(s, key as CFString) as? NSNumber)?.intValue
    }

    private func registryID(_ s: IOHIDServiceClient) -> UInt64? {
        (IOHIDServiceClientGetRegistryID(s) as? NSNumber)?.uint64Value
    }

    /// Fresh client each call: a simple client that is not scheduled keeps the service list it had when it was created, so
    /// one made while the controller slept never sees the receiver's consumer service (measured 2026-11-10: a client made
    /// before the wake still listed 148 services and no match 3 s after a new client listed 149 and one match). The newest
    /// client is kept so the services it returned stay valid until the next call.
    private func matching() -> [(id: UInt64, service: IOHIDServiceClient)] {
        client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let client else { known = [:]; return [] }
        let all = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        let found: [(id: UInt64, service: IOHIDServiceClient)] = all.compactMap { s in
            guard number(s, "VendorID") == ConsumerKeyMute.vendorID, number(s, "ProductID") == ConsumerKeyMute.productID,
                  number(s, "PrimaryUsagePage") == ConsumerKeyMute.usagePage, let id = registryID(s) else { return nil }
            return (id, s)
        }
        known = Dictionary(found.map { ($0.id, $0.service) }, uniquingKeysWith: { _, last in last })   // valid as long as `client` is
        return found
    }

    func matchingServiceIDs() -> [UInt64] { matching().map(\.id) }

    func userKeyMapping(of id: UInt64) -> [[String: NSNumber]]? {
        guard let s = matching().first(where: { $0.id == id })?.service,
              let raw = IOHIDServiceClientCopyProperty(s, ConsumerKeyMute.propertyName as CFString) as? [[String: Any]]
        else { return nil }
        return raw.map { entry in entry.compactMapValues { value in value as? NSNumber } }
    }

    func setUserKeyMapping(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool {
        write(pairs, to: matching().first(where: { $0.id == id })?.service)
    }

    func setUserKeyMappingKnown(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool {
        write(pairs, to: known[id])
    }

    /// The one place the property is set, and only ever on one named service (never the event system as a whole).
    private func write(_ pairs: [[String: NSNumber]], to service: IOHIDServiceClient?) -> Bool {
        guard let service else { return false }
        return IOHIDServiceClientSetProperty(service, ConsumerKeyMute.propertyName as CFString, pairs as CFArray)
    }
}

// MARK: Service arrival

/// Calls `onAppear` (on the given queue) when an HID device of the receiver's Consumer interface appears. The HID event
/// service that carries `UserKeyMapping` registers a moment after the device, which is why `ConsumerKeyMute` retries.
/// The `SyntheticPadWatcher` pattern: an IOKit first-match notification delivered on the owner's queue; nothing polls.
/// All methods are called on that queue.
final class ConsumerServiceWatcher: @unchecked Sendable {
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = 0
    private var onAppear: (() -> Void)?

    func start(on queue: DispatchQueue, onAppear: @escaping () -> Void) {
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        guard let match = IOServiceMatching("IOHIDDevice") as NSMutableDictionary? else { IONotificationPortDestroy(p); return }
        match["IOPropertyMatch"] = ["VendorID": ConsumerKeyMute.vendorID, "ProductID": ConsumerKeyMute.productID,
                                    "PrimaryUsagePage": ConsumerKeyMute.usagePage]
        self.onAppear = onAppear
        port = p
        IONotificationPortSetDispatchQueue(p, queue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let kr = IOServiceAddMatchingNotification(p, kIOFirstMatchNotification, match as CFDictionary, { ref, iter in
            Unmanaged<ConsumerServiceWatcher>.fromOpaque(ref!).takeUnretainedValue().drain(iter, notify: true)
        }, refcon, &iterator)
        guard kr == KERN_SUCCESS else {
            ConsumerKeyMute.log.error("service watcher: IOServiceAddMatchingNotification failed (\(kr))")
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
