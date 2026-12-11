import SwiftUI

// K2d of docs/plans/omega-keys-driver-plan.md: what GDHub tells the developer about where the Omega's keys come from. Developer-only in K2: with GDHub ▸ Developer
// not ticked there is no keys line on the page and no line in the Driver menu. The texts are the approved mockup's (docs/mockups/k2-keys-status.html, the `S`
// array of its script), copied as they are; the one exception is row 4, whose build numbers are the real ones.

/// The situations of the mockup, rows 1 to 9. Rows 1 to 7 come from the engine's `keysSource`; rows 8 and 9 are the app's own.
enum OmegaKeysSituation: Equatable {
    /// 1. GDHub only.
    case driver
    /// 2. Shared.
    case shared
    /// 3. At the next connect.
    case nextConnect
    /// 4. Driver too old: the installed build and the build this app carries (nil: not known).
    case driverTooOld(installed: Int?, needed: Int?)
    /// 5. Receiver not checked.
    case checkingReceiver
    /// 6. New firmware.
    case newFirmware
    /// 7. Stalled.
    case stalled
    /// 8. Engine away: the keys driver holds the keys, nobody has registered to get them.
    case engineAway
    /// 9. Controller off.
    case controllerOff

    /// One row's texts: the Omega's page line (nil: no line), its tooltip, the Driver menu's line and whether the line is amber.
    struct Texts: Equatable {
        var page: String?
        var tip: String
        var menu: String
        var warn: Bool
    }

    /// The mockup's row number (1...9).
    var row: Int {
        switch self {
        case .driver: return 1
        case .shared: return 2
        case .nextConnect: return 3
        case .driverTooOld: return 4
        case .checkingReceiver: return 5
        case .newFirmware: return 6
        case .stalled: return 7
        case .engineAway: return 8
        case .controllerOff: return 9
        }
    }

    var texts: Texts {
        switch self {
        case .driver:
            return Texts(page: "Keys: GDHub only (driver)",
                         tip: "GDHub's driver reads the Omega's paddles, side buttons, G-keys and touchpad. No other program gets them (GeForce NOW, games, the Mac's own keys); GDHub sends what you mapped.",
                         menu: "Omega keys: GDHub's driver holds them", warn: false)
        case .shared:
            return Texts(page: "Keys: shared — other programs get them too",
                         tip: "macOS reads the Omega's keys as it always did. GDHub still maps them, but programs that read the keys themselves (GeForce NOW) also get the controller's own key.",
                         menu: "Omega keys: shared (as macOS reads them)", warn: false)
        case .nextConnect:
            return Texts(page: "Keys: shared until the next connect — switch the controller off and on",
                         tip: "GDHub's driver takes the keys only when the controller links. Until then macOS reads them as before.",
                         menu: "Omega keys: GDHub's driver takes them at the next connect", warn: true)
        case .driverTooOld(let installed, let needed):
            // Row 4: the mockup's literal "27" and "28" are the real installed and bundled builds.
            let n = installed.map(String.init) ?? "?", m = needed.map(String.init) ?? "?"
            return Texts(page: "Keys: shared — driver build \(n) cannot pass keys to GDHub (needs build \(m))",
                         tip: "Install the new driver (Driver menu) to use this. Until then macOS reads the keys as before.",
                         menu: "Omega keys: shared — driver build \(n) is too old", warn: false)
        case .checkingReceiver:
            return Texts(page: "Keys: shared — GDHub is checking this receiver first",
                         tip: "GDHub takes the keys only from a receiver whose keyboard description it has checked. It does that once, while macOS reads the keys.",
                         menu: "Omega keys: shared — checking the receiver", warn: false)
        case .newFirmware:
            return Texts(page: "Keys: shared — this receiver firmware is new to GDHub",
                         tip: "GDHub leaves the keys to macOS rather than read a layout it does not know. GDHub's mapping keeps working the shared way.",
                         menu: "Omega keys: shared — new receiver firmware", warn: false)
        case .stalled:
            return Texts(page: "Keys: stalled — switch the controller off and on",
                         tip: "GDHub's driver still holds the keys, but nothing arrives. An off and on starts them again. GDHub never resets the receiver itself, because that would send it a request.",
                         menu: "Omega keys: stalled (nothing for 3 s)", warn: true)
        case .engineAway:
            return Texts(page: "Keys: held by GDHub's driver, waiting for GDHub's engine",
                         tip: "The keys pause until the engine is back (your choice: keep the last mapping). Switch the controller off and on to give them back to macOS meanwhile.",
                         menu: "Omega keys: held, no engine connected", warn: true)
        case .controllerOff:
            return Texts(page: nil, tip: "", menu: "Omega keys: controller off", warn: false)
        }
    }

    /// What the keys driver says of the receiver, for row 8: its slot 0 (interface 1) is claimed, and a feed is registered (the engine is listening).
    struct DriverFacts: Equatable {
        var slotPresent: Bool
        var feedRegistered: Bool
    }

    /// The one decision. Row 9 first (the receiver has no keyboard channel while the controller is off), then row 8 (the keys driver holds interface 1 and
    /// no feed is registered, whatever the engine's status says), then rows 1 to 7 from the engine's `keysSource`. An engine that says nothing of it (an
    /// older one, or no engine) leaves the keys to macOS: row 2.
    static func decide(controllerOn: Bool, keysSource: EngineKeysSource?, driver: DriverFacts?, installedBuild: Int?, bundledBuild: Int?) -> OmegaKeysSituation {
        guard controllerOn else { return .controllerOff }
        if let driver, driver.slotPresent, !driver.feedRegistered { return .engineAway }
        guard let keysSource else { return .shared }
        switch keysSource.kind {
        case .driver: return .driver
        case .shared: return .shared
        case .nextConnect: return .nextConnect
        case .driverTooOld: return .driverTooOld(installed: keysSource.driverBuild ?? installedBuild, needed: bundledBuild)
        case .checkingReceiver: return .checkingReceiver
        case .newFirmware: return .newFirmware
        case .stalled: return .stalled
        }
    }
}

/// What the Omega's page and the Driver menu show of the keys, kept up to date from the engine's status, the controller's state and, for row 8, the keys
/// driver's own status (read only while Developer is ticked, at most every 2 s). Nothing is sent to the controller.
@MainActor
final class KeysStatusModel: ObservableObject {
    /// The situation to show; nil while GDHub ▸ Developer is not ticked (nothing shows then).
    @Published private(set) var situation: OmegaKeysSituation?
    /// What the switch says now (the Driver menu's checkmark).
    @Published private(set) var choice: OmegaKeysPath

    private let defaults: UserDefaults
    private let developerOn: () -> Bool
    private let probe: KeysProbeControlling
    private let installedBuild: () -> Int?
    private let bundledBuild: () -> Int?
    private let interval: TimeInterval
    private var controllerOn = false
    private var keysSource: EngineKeysSource?
    private var driverFacts: OmegaKeysSituation.DriverFacts?
    private var task: Task<Void, Never>?
    /// The keys driver was asked for its status this many times (tests).
    private(set) var probeCount = 0

    init(defaults: UserDefaults = .standard, developerOn: (() -> Bool)? = nil, probe: KeysProbeControlling = KeysProbeClient(),
         installedBuild: @escaping () -> Int? = { nil }, bundledBuild: @escaping () -> Int? = { nil }, interval: TimeInterval = 2) {
        self.defaults = defaults
        self.developerOn = developerOn ?? { DeveloperSetting.isOn(defaults) }
        self.probe = probe
        self.installedBuild = installedBuild
        self.bundledBuild = bundledBuild
        self.interval = interval
        choice = OmegaKeysPath.current(defaults: defaults)
    }

    deinit { task?.cancel() }

    /// Starts the 2 s tick (a status read only while Developer is ticked).
    func start() {
        guard task == nil else { return }
        let seconds = interval
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    func stop() { task?.cancel(); task = nil }

    /// One tick: reads the switch, and (Developer ticked only) the keys driver's status for row 8, then works the situation out again.
    func poll() async {
        choice = OmegaKeysPath.current(defaults: defaults)
        if developerOn() {
            probeCount += 1
            let probe = self.probe
            let status = await withCheckedContinuation { (cont: CheckedContinuation<KeysProbeStatus?, Never>) in
                DispatchQueue.global(qos: .utility).async { cont.resume(returning: probe.status().status) }
            }
            driverFacts = status.map { s in
                OmegaKeysSituation.DriverFacts(slotPresent: s.interface(0)?.present == true, feedRegistered: s.feedRegistered)
            }
        } else {
            driverFacts = nil
        }
        recompute()
    }

    /// What the engine last said of the keys source (`keysPathStatus` writes it down).
    var engineKeysSource: EngineKeysSource? { keysSource }

    /// The engine's word on the Omega (`EngineDeviceStatus.keysSource`; nil: it says nothing).
    func receive(keysSource: EngineKeysSource?) {
        guard keysSource != self.keysSource else { return }
        self.keysSource = keysSource
        recompute()
    }

    /// The controller is on (or asleep) and linked; false: off, or the receiver is not there.
    func setController(on: Bool) {
        guard on != controllerOn else { return }
        controllerOn = on
        recompute()
    }

    /// The Driver menu's choice: writes the key the engine polls.
    func choose(_ path: OmegaKeysPath) {
        OmegaKeysPath.write(path, defaults: defaults)
        choice = path
    }

    func recompute() {
        let next: OmegaKeysSituation? = developerOn()
            ? OmegaKeysSituation.decide(controllerOn: controllerOn, keysSource: keysSource, driver: driverFacts,
                                        installedBuild: installedBuild(), bundledBuild: bundledBuild())
            : nil
        if next != situation { situation = next }
    }
}

/// The Omega's page: one line under the status line (Developer only), amber where the situation warns, never red; no line when the controller is off.
struct KeysStatusLine: View {
    @ObservedObject var model: KeysStatusModel

    var body: some View {
        if let texts = model.situation?.texts, let page = texts.page {
            HStack(spacing: 8) {
                Text(page)
                    .font(.callout)
                    .foregroundStyle(texts.warn ? Color.orange : Color.secondary)
                    .help(texts.tip)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .accessibilityIdentifier("listed.keys")
        }
    }
}

/// The Driver menu's lines for the Omega's keys: the situation, and the switch (Developer only; the menu itself is).
struct KeysStatusMenu: View {
    @ObservedObject var model: KeysStatusModel

    static let sharedTitle = "Shared, as before"
    static let driverTitle = "GDHub's driver"
    static let note = "A change takes effect the next time the controller links: switch it off and on."

    var body: some View {
        if let situation = model.situation {
            Text(situation.texts.menu)
            Menu("Omega keys read by") {
                choiceButton(.shared, Self.sharedTitle)
                choiceButton(.driver, Self.driverTitle)
                Divider()
                Button(Self.note) {}.disabled(true)
            }
        }
    }

    @ViewBuilder private func choiceButton(_ path: OmegaKeysPath, _ title: String) -> some View {
        Button { model.choose(path) } label: {
            if model.choice == path { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}
