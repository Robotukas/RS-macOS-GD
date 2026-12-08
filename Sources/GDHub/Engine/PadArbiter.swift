import Foundation
import os

/// Whether this device drives GDHub's one game pad: the one-bool check the frame paths read (on `vhidQueue`, where the arbiter writes it).
/// A device's frame reaches the router (keys and mouse), the pad sink and the frame edges' switching outputs only while this is true.
final class PadDriveGate: @unchecked Sendable {
    fileprivate(set) var drives = false
}

/// "Something was pressed or moved" on a controller (docs/plans/omega-plan.md §4): a button, hat or extra-bit change, a trigger change over
/// 80, or a stick change over 4000: learn's own numbers (`LearnSession`). Stepped with every frame of a controller that has a rival; pure
/// and allocation-free. Triggers and sticks are compared with the value at the last activity, so a slow drift adds up and a still stick
/// never fires. The software-mode flag (extra bit 6) is the controller's own state, not a press.
struct ControllerActivityDetector: Equatable {
    static let triggerThreshold = 80
    static let stickThreshold = 4000

    private var reference = GamepadFrame()

    /// True when `f` is activity.
    mutating func step(_ f: GamepadFrame) -> Bool {
        var active = false
        let ignored = ~GamepadFrame.softwareModeExtraMask
        if f.buttons != reference.buttons || f.hat != reference.hat || f.extra & ignored != reference.extra & ignored {
            active = true
            reference.buttons = f.buttons; reference.hat = f.hat; reference.extra = f.extra
        }
        if abs(Int(f.lt) - Int(reference.lt)) > Self.triggerThreshold { active = true; reference.lt = f.lt }
        if abs(Int(f.rt) - Int(reference.rt)) > Self.triggerThreshold { active = true; reference.rt = f.rt }
        if abs(Int(f.x) - Int(reference.x)) > Self.stickThreshold { active = true; reference.x = f.x }
        if abs(Int(f.y) - Int(reference.y)) > Self.stickThreshold { active = true; reference.y = f.y }
        if abs(Int(f.z) - Int(reference.z)) > Self.stickThreshold { active = true; reference.z = f.z }
        if abs(Int(f.rz) - Int(reference.rz)) > Self.stickThreshold { active = true; reference.rz = f.rz }
        return active
    }

    /// The controller went quiet or away: the next frame is compared with a controller at rest.
    mutating func reset() { reference = GamepadFrame() }
}

/// What a change of driver (or the driver going away) does to the engine, in the order `PadArbiter` calls it (§4). All on `vhidQueue`.
protocol PadArbiterEffects: AnyObject {
    /// 1: nothing stays held: the router forgets what it holds and the poster lets go of every key and button (`.controllerGone`).
    func releaseHeldOutputs()
    /// 2: the pad goes neutral (the sink's own neutral; while the driver path is LIVE the driver's, inside the stand-down).
    func padNeutral()
    /// 3: the echo state is reset explicitly (the sink resets it only when the echo parameters differ).
    func resetEchoState()
    /// 4: the mapping the new driver runs (`core.setMapping`, `router.setMapping`).
    func setMapping(forDevice id: String)
    /// 4: the driving device's status, so auto-publish and neutral-on-sleep follow whichever controller drives.
    func controllerStatus(_ status: ControllerStatus)
    /// 5: the driver is told the mapping changed (the supervisor stands down, or arms again).
    func invalidateMapping()
    /// A change of who drives (the log and the status file); called first.
    func driverChanged(from: String?, to: String?)
}

/// Decides which controller drives GDHub's one game pad (docs/plans/omega-plan.md §4, V3-Q3's default "the controller last pressed
/// drives"). Pure: no IOKit, no engine objects. Confined to `vhidQueue`.
///
/// - **The start rule.** When a controller becomes active and nobody drives, it drives without a press. When the driver goes away and
///   exactly one other is active, that one drives; with none active nobody drives and the pad is told "not active".
/// - **Last pressed.** Activity (`activity(_:)`) of an active controller that does not drive makes it the driver.
/// - **Everything that acts on the pad goes through here**, for the driving device only: a non-driving controller's presence changes
///   never let go of the driver's keys, send a neutral or change `controllerActive`.
/// - **The stand-down.** While a device without a driver path drives, `standDownReason` says why the driver (the dext's tap) is offered
///   no mapping; it comes back only after a device with a driver path has driven for 2 s without a break (`rearmAfterNs`), when one
///   `invalidateMapping` arms it again. With only devices that have a driver path registered it is always nil.
///
/// With one device registered the sequences are exactly what the engine did before there was an arbiter: a driver going away lets go of
/// the router and the poster, then tells the core the status; a controller becoming active tells the core `.active`.
final class PadArbiter {
    struct Device: Equatable {
        let id: String
        let displayName: String
        /// The driver's tap can drive the pad for this device (the Envision's). A device without one stands the driver down.
        let hasDriverPath: Bool
    }

    /// A device with a driver path must have driven this long, without a break, before the driver is offered a mapping again.
    static let rearmAfterNs: UInt64 = 2_000_000_000
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    private let devices: [Device]
    private let scheduler: SinkScheduler
    private weak var effects: PadArbiterEffects?
    private var statuses: [String: ControllerStatus]
    private var activityStamp: [String: UInt64] = [:]
    private var stamp: UInt64 = 0
    private var gates: [String: PadDriveGate] = [:]
    private var rearmTimer: SinkTimer?
    /// Whose mapping the core holds (starts as the first device's: the engine is built with it).
    private(set) var mappingOwner: String
    private(set) var driver: String?
    /// A device without a driver path has driven, and no device with one has driven for 2 s since.
    private(set) var standDown = false
    /// Counts for the log and the tests.
    private(set) var driverChanges = 0
    private(set) var ignoredPresence = 0

    init(devices: [Device], scheduler: SinkScheduler, effects: PadArbiterEffects) {
        precondition(!devices.isEmpty)
        self.devices = devices
        self.scheduler = scheduler
        self.effects = effects
        statuses = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, ControllerStatus.disconnected) })
        mappingOwner = devices[0].id
        for d in devices { gates[d.id] = PadDriveGate() }
    }

    /// More than one device is registered: frames of every device are checked for activity.
    var hasRivals: Bool { devices.count > 1 }

    func gate(for id: String) -> PadDriveGate { gates[id] ?? PadDriveGate() }
    func drives(_ id: String) -> Bool { driver == id }
    func status(of id: String) -> ControllerStatus { statuses[id] ?? .disconnected }
    func displayName(of id: String) -> String { devices.first { $0.id == id }?.displayName ?? id }
    private func device(_ id: String) -> Device? { devices.first { $0.id == id } }

    /// The sentence the mapping offer answers with while the driver must not be offered the mapping, or nil.
    var standDownReason: String? {
        guard standDown else { return nil }
        if let d = driver, let dev = device(d), !dev.hasDriverPath { return "the \(dev.displayName) drives the game pad; it has no driver path" }
        let tapless = devices.filter { !$0.hasDriverPath }.map(\.displayName).joined(separator: ", ")
        return "the driver path waits until a controller with one has driven the game pad for 2 s (after the \(tapless))"
    }

    /// The mapping offer the driver's supervisor is given: `.unsupported` while the arbiter stands the driver down (which the supervisor treats as
    /// "stand down: INERT, the engine posts", not a fault), else exactly what `underlying` says. Wraps the engine's closure, so a change of that
    /// closure's signature composes with it.
    func offer(_ underlying: () -> MappingOffer) -> MappingOffer {
        if let why = standDownReason { return .unsupported(why) }
        return underlying()
    }

    // MARK: Inputs

    /// A device's presence changed. Calls only for a change.
    func presence(_ id: String, _ status: ControllerStatus) {
        guard statuses[id] != nil, statuses[id] != status else { return }
        statuses[id] = status
        if driver == id {
            guard status != .active else { return }
            if let next = pickActive(excluding: id) { setDriver(next, leaving: status) } else { setDriver(nil, leaving: status) }
        } else if status == .active {
            if driver == nil { setDriver(id, leaving: status) } else { ignoredPresence += 1 }
        } else if driver == nil {
            // Nobody drives and a controller changed between its not-active states (asleep, then disconnected, or the interface coming up):
            // what the engine always did for the Envision then, router and poster let go and the core hears the status.
            effects?.releaseHeldOutputs()
            effects?.controllerStatus(status)
        } else {
            ignoredPresence += 1             // a controller that does not drive went quiet: the driver is untouched
        }
    }

    /// A controller was pressed or moved (the caller's `ControllerActivityDetector` said so). The last one pressed drives.
    func activity(_ id: String) {
        guard statuses[id] == .active else { return }
        stamp += 1
        activityStamp[id] = stamp
        if driver != id { setDriver(id, leaving: .active) }
    }

    /// The most recently active of the active devices other than `excluding`; with no activity seen, or a tie, the first registered.
    private func pickActive(excluding id: String?) -> String? {
        var best: Device?
        for d in devices where d.id != id && statuses[d.id] == .active {
            if let b = best, (activityStamp[d.id] ?? 0) <= (activityStamp[b.id] ?? 0) { continue }
            best = d
        }
        return best?.id
    }

    // MARK: A change of driver

    private func setDriver(_ new: String?, leaving status: ControllerStatus) {
        let old = driver
        guard old != new else { return }
        driver = new
        driverChanges += 1
        rearmTimer?.cancel(); rearmTimer = nil
        for (id, g) in gates { g.drives = id == new }
        if let n = new, let dev = device(n), !dev.hasDriverPath { standDown = true }
        effects?.driverChanged(from: old, to: new)
        switch (old, new) {
        case (_, nil):
            effects?.releaseHeldOutputs()
            effects?.controllerStatus(status)
        case (nil, let y?):
            if mappingOwner != y {
                effects?.resetEchoState()
                effects?.setMapping(forDevice: y)
                mappingOwner = y
                effects?.controllerStatus(.active)
                effects?.invalidateMapping()
            } else {
                effects?.controllerStatus(.active)
            }
        case (_?, let y?):
            effects?.releaseHeldOutputs()
            effects?.padNeutral()
            effects?.resetEchoState()
            effects?.setMapping(forDevice: y)
            mappingOwner = y
            effects?.controllerStatus(.active)
            effects?.invalidateMapping()
        }
        scheduleRearmIfDue()
    }

    private func scheduleRearmIfDue() {
        guard standDown, let d = driver, let dev = device(d), dev.hasDriverPath else { return }
        rearmTimer = scheduler.after(Self.rearmAfterNs) { [weak self] in
            guard let self, self.standDown, let d = self.driver, self.device(d)?.hasDriverPath == true else { return }
            self.rearmTimer = nil
            self.standDown = false
            Self.log.notice("pad: \(self.displayName(of: d), privacy: .public) has driven for 2 s; the driver path may arm again")
            self.effects?.invalidateMapping()
        }
    }
}
