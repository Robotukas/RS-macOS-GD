import Foundation

/// K2c of docs/plans/omega-keys-driver-plan.md: where the engine reads the Omega receiver's keys from.
/// The `omegaKeysPath` defaults key (`defaults write com.interlinked.gdhub omegaKeysPath -string driver`), read every 2 s by the keys client's tick, so it
/// changes while the engine runs (K2d's Developer item writes it, the way the Driver menu writes `inputPath`).
/// - `shared` (the default, and every value this build does not know): macOS's own HID driver reads the interface and the engine reads it beside it
///   (`KeyListReader`). Nothing is armed and no feed is registered.
/// - `driver`: GDHub's own driver holds interface 1 and pushes the reports to the engine. The claim happens at the next controller off/on; going back to
///   `shared` disarms, and the hold ends at the next off/on.
enum OmegaKeysPath: String, Equatable, Sendable {
    case shared, driver

    static let defaultsKey = "omegaKeysPath"

    /// Nothing, a non-string and every unknown string are `shared`: a value this build does not understand must not arm the driver.
    init(defaultsValue: Any?) {
        let raw = (defaultsValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = raw == "driver" ? .driver : .shared
    }

    static func current(defaults: UserDefaults = .standard) -> OmegaKeysPath { OmegaKeysPath(defaultsValue: defaults.object(forKey: defaultsKey)) }

    /// K2d: the one way the app changes the switch (the Developer-only Driver menu and the template "Keys only through GDHub"): the same key the engine's keys
    /// client polls every 2 s, written the way `DriverManager.writeInputPath` writes `inputPath`. Nothing else is written: the engine needs no choice counter.
    static func write(_ value: OmegaKeysPath, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: defaultsKey)
    }
}

/// Where the Omega's keys come from right now, for the status file (additive: `EngineDeviceStatus.keysSource`, nil from an older engine). The cases are the
/// situations of the approved mockup (docs/mockups/k2-keys-status.html, rows 1 to 7); the texts are the app's (K2d). Rows 8 (the engine is away) and 9
/// (the controller is off) are the app's to tell, not the engine's.
struct EngineKeysSource: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        /// Row 1: GDHub's driver holds the keys and pushes them.
        case driver
        /// Row 2: the switch says shared.
        case shared
        /// Row 3: the switch says driver and it is armed; the driver takes the keys at the next controller off/on.
        case nextConnect
        /// Row 4: the keys root answers protocol 1 or is missing (an older driver, or none): `driverBuild` is the installed build when it said.
        case driverTooOld
        /// Row 5: no firmware memory yet; the shared reader is about to record it.
        case checkingReceiver
        /// Row 6: the driver declined on firmware or descriptor, or the shared reader saw a descriptor that is not the pin.
        case newFirmware
        /// Row 7: the driver holds the keys but its reads have stopped.
        case stalled
    }

    var kind: Kind
    /// A short reason for the log and Developer; never the app's wording.
    var reason: String?
    /// The installed driver's build number, when it answered a hello (row 4 says "build 27").
    var driverBuild: Int?

    init(_ kind: Kind, reason: String? = nil, driverBuild: Int? = nil) {
        self.kind = kind
        self.reason = reason
        self.driverBuild = driverBuild
    }

    /// What the driver side knows, as the keys client reports it.
    struct DriverFacts: Equatable, Sendable {
        /// The keys root is missing, or answers a protocol this build does not speak (`build` when it said); nil: it answered protocol 2.
        var tooOld: (build: Int?, note: String)? = nil
        /// The driver holds interface 1 (slot 0 present).
        var held = false
        /// The driver declined the last claim on firmware or descriptor.
        var declinedFirmware = false
        /// The driver's reads have stopped (its own flag, or no packet after a wake and a kick).
        var stalled = false
        /// The last driver build seen in a hello.
        var build: Int? = nil

        static func == (a: DriverFacts, b: DriverFacts) -> Bool {
            a.tooOld?.build == b.tooOld?.build && a.tooOld?.note == b.tooOld?.note && a.held == b.held && a.declinedFirmware == b.declinedFirmware
                && a.stalled == b.stalled && a.build == b.build
        }
    }

    /// The one decision. `sharedLayoutKnown`: the shared reader's verdict on the descriptor it saw (false: not the pin; nil: it has not seen one).
    static func decide(wants: OmegaKeysPath, hasMemory: Bool, sharedLayoutKnown: Bool?, driver: DriverFacts) -> EngineKeysSource {
        if driver.held {
            return driver.stalled ? EngineKeysSource(.stalled, reason: "the driver holds the keys but its reads have stopped", driverBuild: driver.build)
                                  : EngineKeysSource(.driver, reason: wants == .driver ? nil : "switched to shared; the driver lets go at the next controller off/on", driverBuild: driver.build)
        }
        if sharedLayoutKnown == false {
            return EngineKeysSource(.newFirmware, reason: "the receiver's report descriptor is not the described one")
        }
        guard wants == .driver else { return EngineKeysSource(.shared) }
        if let old = driver.tooOld { return EngineKeysSource(.driverTooOld, reason: old.note, driverBuild: old.build) }
        if !hasMemory { return EngineKeysSource(.checkingReceiver, reason: "no firmware memory yet: the shared reader records it when it opens the interface", driverBuild: driver.build) }
        if driver.declinedFirmware { return EngineKeysSource(.newFirmware, reason: "the driver declined: other firmware or report descriptor than remembered", driverBuild: driver.build) }
        return EngineKeysSource(.nextConnect, reason: "armed; the driver takes the keys at the next controller off/on", driverBuild: driver.build)
    }
}
