import Foundation
import Combine

/// What the list says of a device GDHub only watches in the I/O Registry (nothing is opened): there or not, and through which
/// identity. "Connected" and "Asleep" need the device's own presence rule, so they come later from the engine.
enum ListedDeviceStatus: Equatable, Sendable {
    case disconnected
    case pluggedIn(role: String)

    var isPluggedIn: Bool {
        if case .pluggedIn = self { return true }
        return false
    }

    /// The words of the row. "Disconnected" is the Envision row's word.
    var label: String {
        switch self {
        case .disconnected: return ControllerStatus.disconnected.label
        case .pluggedIn(let role): return role.hasPrefix("cable") ? "Plugged in by cable" : "Receiver plugged in"
        }
    }

    /// The role to report when several identities are present: "linked" first, then "pcMode", then any other (in the
    /// description's order).
    static func from(present: Set<USBID>, description: DeviceDescription) -> ListedDeviceStatus {
        let here = description.identities.filter { present.contains($0.usbID) }
        for role in ["linked", "pcMode"] {
            if let i = here.first(where: { $0.role == role }) { return .pluggedIn(role: i.role) }
        }
        if let i = here.first { return .pluggedIn(role: i.role) }
        return .disconnected
    }
}

/// A device that is listed in the sidebar and has no decoding yet: its description and its status from the USB watch.
@MainActor
final class ListedDevice: ObservableObject, Identifiable {
    let description: DeviceDescription
    @Published var status: ListedDeviceStatus = .disconnected

    /// Developer mode on this device's page (GDHub ▸ Developer must be on): the picker of its own rows, "Driven by Listening only",
    /// Start / Stop. nil while the mode is off. The Envision's mode lives on `EnvisionProDevice.dev` and is not touched by this one.
    @Published private(set) var dev: DevSession? {
        // The input monitor steps aside the moment Developer mode begins: a run must find the Xbox-protocol interface free.
        didSet {
            inputMonitor?.setDeveloperMode(dev != nil)
            mapping?.developerChanged(on: dev != nil)           // Developer mode and Mapping exclude each other, as on the Envision's page
        }
    }
    /// What a session runs against (the app's driver manager; set once by `AppModel`). Without it the mode cannot begin.
    var driverForDeveloper: DriverManager?
    /// Where this device's session reads templates and writes reports; nil = the support folder (tests pass their own).
    var developerTemplateFolder: URL?
    var developerReportDirectory: URL?
    var developerDefaults: UserDefaults = .standard
    /// The listening rows' read-only interface lease on the engine link (engine mode only; nil elsewhere): a row whose template lists USB
    /// interfaces asks the engine to let go of the one it reads before its own tap opens it.
    var developerInterfaceLease: DevInterfaceLeasing?
    /// What a row asks of the background engine over the link (the key silence's check, docs/plans/omega-plan.md V3.5, P2); engine mode only.
    var developerEngine: DevEngineOps?
    /// How the session is made. nil = the real one; tests set it to give the session fakes for the raw tap and the USB watcher.
    var developerSessionFactory: (@MainActor (ListedDevice, DriverManager) -> DevSession)?

    /// The device's drawing, when the app bundles one for it (`<id>-layout.json`, found by that name and nothing else), and one zone
    /// geometry per control worked out once. Read-only: nothing on the page changes either of them.
    let layout: ControlLayout?
    let zoneGeometry: [String: ZoneGeometry]

    /// The Developer input monitor (page panel and own window), when the description says what to read (`listen`); nil for a device
    /// whose page has none of its own to build. Nothing is opened until somebody shows it.
    let inputMonitor: DevInputMonitor?

    /// Mapping mode and the controller's own profiles (docs/plans/omega-plan.md O7), for a device whose description allows it (`allowsMapping`) and
    /// that has a drawing; nil otherwise (its page then has neither the mode switch nor the profile chip).
    let mapping: ListedMappingModel?

    /// What the engine's input mirror says is held on this controller, for the page's lighting (docs/plans/omega-plan.md V3-Q5, O3c): a game pad only the
    /// engine can read (the Omega's) is lit from here, without Developer mode, as the Envision's page is lit from the frames the app reads itself.
    let pressLights = ListedPressLights()
    /// How the page asks the engine for it (engine mode only; nil elsewhere: nothing is asked, nothing lights).
    var inputMirror: InputMirrorSubscribing? { didSet { reconcileMirror() } }
    private var pageShown = false
    /// The profile in force has a TrackPad Shifter whose zones are shown on the Mac's screen while it is held (docs/plans/omega-plan.md, O7f): the app asks
    /// the engine for the controller's input even while the page is not shown, so that the strip works with the window closed.
    private var stripWanted = false
    /// The app draws the strip itself (in-app mode). In engine mode the strip's helper process does (`GDHub --strip`, O7h), from the engine's zones-only feed, so
    /// the app asks for no input for it: it would only make the engine encode frames for nothing, with the page closed.
    var appShowsStrip = true { didSet { if appShowsStrip != oldValue { reconcileMirror() } } }
    private var stripSub: AnyCancellable?
    private var engineLinkUp = false
    private var mirrorWanted = false
    /// A subscription's answer that comes after the page has gone, or the link has, is not the current one's.
    private var mirrorGeneration = 0

    nonisolated var id: String { description.id }
    var displayName: String { description.displayName }

    /// A listed device with the bundled drawing of its id, if there is one.
    convenience init(description: DeviceDescription) {
        self.init(description: description, layout: ControlLayout.loadBundled(forDevice: description.id))
    }

    /// A listed device with the given drawing (nil: none; the page says so in words). Tests use this one.
    init(description: DeviceDescription, layout: ControlLayout?, monitorFactories: DevInputMonitor.Factories = .real,
         mappingStores: ListedMappingStores? = nil) {
        self.description = description
        self.layout = layout
        self.mapping = description.allowsMapping ? layout.map { ListedMappingModel(description: description, layout: $0, stores: mappingStores) } : nil
        self.zoneGeometry = ZoneGeometry.cache(for: layout)
        self.inputMonitor = DevInputMonitor(description: description, layout: layout, factories: monitorFactories)
        stripSub = self.mapping?.$mapping
            .map { $0.trackpadShifterZones.values.contains { $0.showOnScreen && !$0.isEmpty } }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] wanted in MainActor.assumeIsolated { self?.setStripWanted(wanted) } }
    }

    /// A TrackPad Shifter's strip is wanted (or no longer): the mirror is kept for it besides the page's own want.
    func setStripWanted(_ on: Bool) {
        guard on != stripWanted else { return }
        stripWanted = on
        reconcileMirror()
    }

    var isStripWanted: Bool { stripWanted }

    /// What the drawing lights from the input monitor (nothing for a device without one).
    var inputLights: DevInputMonitorLights { inputMonitor?.lights ?? .none }

    /// Switches Developer mode on for this device. Refused (false) while it is on or when there is no driver manager.
    @discardableResult
    func beginDeveloper() -> Bool {
        guard dev == nil, let driver = driverForDeveloper else { return false }
        dev = developerSessionFactory?(self, driver)
            ?? DevSession(listed: self, driver: driver, defaults: developerDefaults, templateFolder: developerTemplateFolder,
                          reportDirectory: developerReportDirectory)
        return true
    }

    /// Switches Developer mode off: stops a run (its report is written), drops the session. Like the Envision's `endDeveloper`.
    func endDeveloper() {
        guard let session = dev else { return }
        if session.isRunning { session.stop() }
        session.shutDown()
        dev = nil
    }

    // MARK: The input mirror

    /// The page is on screen (or not). The engine is asked for the controller's input only while it is, and only while the link is up.
    func setPageShown(_ on: Bool) {
        guard on != pageShown else { return }
        pageShown = on
        reconcileMirror()
    }

    /// The engine link came up (a first connection, a reconnect, a new engine) or went. A subscription ended with the old connection, so a link that
    /// comes back asks again.
    func setEngineLink(up: Bool) {
        guard up != engineLinkUp else { return }
        engineLinkUp = up
        reconcileMirror()
    }

    /// The engine's changes of this controller's input (`EngineEvent.inputChanges`). Ignored when nothing is asked for: a late event after the page
    /// went away is not lit.
    func receive(inputChanges entries: [EngineInputEntry]) {
        guard mirrorWanted, pressLights.isUp else { return }
        pressLights.apply(entries)                          // a key no control owns lights nothing (`EngineInputLive.apply` skips it)
        mapping?.receive(input: entries)                    // "Learn its key…" reads them (a key no control owns, and the presses)
    }

    var inputMirrorWanted: Bool { mirrorWanted }

    private func reconcileMirror() {
        let wanted = (pageShown || (stripWanted && appShowsStrip)) && engineLinkUp && inputMirror != nil && description.engineRead != nil
        guard wanted != mirrorWanted else { return }
        mirrorWanted = wanted
        mirrorGeneration += 1
        guard let mirror = inputMirror else { setMirrorUp(false); return }
        if wanted {
            let generation = mirrorGeneration
            let device = id
            mirror.subscribe(device: device) { [weak self] ok in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.mirrorGeneration == generation, self.mirrorWanted else { return }
                        self.setMirrorUp(ok)
                    }
                }
            }
        } else {
            mirror.unsubscribe(device: id)
            setMirrorUp(false)
        }
    }

    /// The engine's mirror of this controller is up or not: the page lights from it, and Learn can be chosen only while it is.
    private func setMirrorUp(_ on: Bool) {
        pressLights.setUp(on)
        mapping?.setMirror(up: on)
    }

    /// The pairs now present on USB.
    func update(present: Set<USBID>) {
        let s = ListedDeviceStatus.from(present: present, description: description)
        if s != status { status = s }
        inputMonitor?.setReceiverPresent(s.isPluggedIn)
    }
}

/// Which device the sidebar has selected.
enum DeviceSelection {
    /// The `@AppStorage` key that holds the selected device's id.
    static let key = "selectedDevice"

    /// The stored id if it names the Envision or a listed device, otherwise the Envision.
    static func resolved(_ stored: String, listed: [String]) -> String {
        stored == DeviceRegistry.envisionID || listed.contains(stored) ? stored : DeviceRegistry.envisionID
    }
}
