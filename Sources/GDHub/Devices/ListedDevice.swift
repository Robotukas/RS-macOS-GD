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
    /// What the engine says of the controller itself (`EngineDeviceStatus.status`): on, asleep or off. nil: no engine, an older one, or a device it
    /// does not read. Only shown while the USB watch says the receiver (or cable) is plugged in.
    @Published private(set) var engineController: ControllerStatus?

    /// The words of the sidebar row and the status line: "Connected" or "Asleep" while the controller is, else the USB watch's words.
    var shownLabel: String { shownController?.label ?? status.label }

    /// The engine's word on the controller, kept only while the receiver is plugged in.
    var shownController: ControllerStatus? {
        guard status.isPluggedIn, let c = engineController, c == .active || c == .asleep else { return nil }
        return c
    }

    /// The engine's status of this controller (`EngineDeviceStatus.status`, nil when it says nothing).
    func receive(engineControllerStatus raw: String?) {
        let c = raw.flatMap(ControllerStatus.init(rawValue:))
        if c != engineController { engineController = c }
        keysStatus?.setController(on: shownController != nil)
    }

    /// K2d: what the Omega's page and the Driver menu say of where its keys come from (Developer only); nil for every other controller.
    var keysStatus: KeysStatusModel?

    /// Developer mode on this device's page (GDHub ▸ Developer must be on): the picker of its own rows, "Driven by Listening only",
    /// Start / Stop. nil while the mode is off. The Envision's mode lives on `EnvisionProDevice.dev` and is not touched by this one.
    @Published private(set) var dev: DevSession? {
        // The input monitor steps aside the moment Developer mode begins: a run must find the Xbox-protocol interface free.
        didSet {
            inputMonitor?.setDeveloperMode(dev != nil)
            mapping?.developerChanged(on: dev != nil)           // Developer mode and Mapping exclude each other, as on the Envision's page
            refreshEditingGate()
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

    /// The device's own layout while it may change (docs/plans/omega-plan.md, O7i-3): its saved layout file when it has one, else the drawing the
    /// app bundles for it (`<id>-layout.json`, found by that name and nothing else); nil when there is no drawing. It reads and writes only this
    /// controller's files (`devices/<id>/`), never the Envision's. Nothing on the page edits it yet.
    let layoutEdit: EditableLayout?
    /// The drawing the page draws, and one zone geometry per control worked out once: what `layoutEdit` holds now.
    var layout: ControlLayout? { layoutEdit?.layout }
    var zoneGeometry: [String: ZoneGeometry] { layoutEdit?.zoneGeometry ?? [:] }
    private var layoutForward: AnyCancellable?
    private var editingSub: AnyCancellable?
    private var gateSub: AnyCancellable?

    /// Edit layout may start now (its place in the Developer menu and the Layout menu is greyed when not): `modeGate.canBeginEditing`, kept as a
    /// published value so that a menu that observes the device follows the modes the page's Mapping model owns (`LayoutEditingHost`).
    @Published private(set) var canBeginEditingLayout = true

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
    var inputMirror: InputMirrorSubscribing? { didSet { applyEnginePad(); reconcileMirror() } }
    private var pageShown = false
    /// The profile in force has a TrackPad Shifter whose zones are shown on the Mac's screen while it is held (docs/plans/omega-plan.md, O7f): the app asks
    /// the engine for the controller's input even while the page is not shown, so that the strip works with the window closed.
    private var stripWanted = false
    /// The app draws the strip itself (in-app mode). In engine mode the strip's helper process does (`GDHub --strip`, O7h), from the engine's zones-only feed, so
    /// the app asks for no input for it: it would only make the engine encode frames for nothing, with the page closed.
    var appShowsStrip = true { didSet { if appShowsStrip != oldValue { reconcileMirror() } } }
    private var stripSub: AnyCancellable?
    private var learnedSub: AnyCancellable?
    private var engineLinkUp = false
    /// The engine says it wants this controller's game pad interface (`EngineDeviceStatus.padWanted`; O7o).
    private var enginePadWanted = false
    private var mirrorWanted = false
    /// A subscription's answer that comes after the page has gone, or the link has, is not the current one's.
    private var mirrorGeneration = 0

    nonisolated var id: String { description.id }
    var displayName: String { description.displayName }

    /// A listed device with the layout it saved, else the bundled drawing of its id, if there is one.
    convenience init(description: DeviceDescription) {
        let store = LayoutStore(files: .device(description.id))
        self.init(description: description, layout: store.load(), layoutStore: store)
    }

    /// A listed device with the given drawing (nil: none; the page says so in words). Tests use this one. `layoutStore` is where the device's
    /// layout is saved (a test gives a folder of its own; nil: the data folder's `devices/<id>/`); `windowLayout` the arrangement of the views
    /// shared by every controller.
    init(description: DeviceDescription, layout: ControlLayout?, monitorFactories: DevInputMonitor.Factories = .real,
         mappingStores: ListedMappingStores? = nil, layoutStore: LayoutStore? = nil, windowLayout: WindowLayout? = nil) {
        self.description = description
        self.layoutEdit = layout.map {
            EditableLayout(layout: $0, store: layoutStore ?? LayoutStore(files: .device(description.id)), windowLayout: windowLayout)
        }
        self.mapping = description.allowsMapping ? layout.map { ListedMappingModel(description: description, layout: $0, stores: mappingStores) } : nil
        self.inputMonitor = DevInputMonitor(description: description, layout: layout, learned: self.mapping?.learned ?? .empty, factories: monitorFactories)
        // O7m: while the engine holds the controller's keyboard interface exclusively, the input monitor reads its keys from the engine's mirror, so the
        // page asks for the mirror when the monitor does.
        inputMonitor?.onEngineInputWantedChange = { [weak self] in self?.reconcileMirror() }
        // The page redraws for a change of the layout or of what the editor shows, and for a move of a view on any controller's page.
        layoutForward = layoutEdit?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // What Mapping mode reads (its drawing's controls, the roles worked out from their labels) follows the layout.
        layoutEdit?.onChange = { [weak self] in
            guard let self, let current = self.layoutEdit?.layout else { return }
            self.mapping?.adoptLayout(current)
        }
        // Edit layout excludes the page's other modes (Mapping, Profiles, Developer mode, Learn all, Re-learn), and they exclude it. The Mapping model
        // is told as it begins and ends; the menus' "can it start" value follows the modes of both.
        editingSub = layoutEdit?.editor.$isEditing.removeDuplicates().sink { [weak self] on in
            // `$isEditing` publishes before the value is set: `on` is the new one.
            MainActor.assumeIsolated {
                self?.mapping?.layoutEditingChanged(on: on)
                self?.refreshEditingGate(editing: on)
            }
        }
        if let mapping {
            gateSub = mapping.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshEditingGate() }
            }
        }
        refreshEditingGate()
        // O7n: a key learned for a G-key is what the monitor's rows call that G-key ("key F21 = G3").
        learnedSub = self.mapping?.$learned
            .removeDuplicates()
            .sink { [weak self] keys in MainActor.assumeIsolated { self?.inputMonitor?.adoptLearned(keys) } }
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
        guard dev == nil, !isEditingLayout, let driver = driverForDeveloper else { return false }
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

    // MARK: Modes

    /// Edit layout is on for this controller's drawing.
    var isEditingLayout: Bool { layoutEdit?.editor.isEditing ?? false }

    /// The one place that says which mode may start on this controller's page, built from its own state (the Envision's is `EnvisionProDevice.modeGate`):
    /// Edit layout from its editor, Developer mode from `dev`, Mapping, Profiles, Learn all and Re-learn from the Mapping model. A listed controller has
    /// no learn of its own beside those (`learning` is Learn all's walk or a wait for a key), and its Mapping model decides display-only.
    var modeGate: ModeGate { gate(editing: isEditingLayout) }

    private func gate(editing: Bool) -> ModeGate {
        let learning: ModeGate.Learning = mapping.map { $0.isWalking ? .guided : ($0.isLearning ? .single : .none) } ?? .none
        return ModeGate(isEditing: editing, devOn: dev != nil, remapping: mapping?.isRemapping ?? false, learning: learning,
                        displayOnly: mapping?.displayOnly ?? false, relearning: mapping?.isRelearning ?? false,
                        profiling: mapping?.isEditingProfiles ?? false)
    }

    private func refreshEditingGate(editing: Bool? = nil) {
        let can = gate(editing: editing ?? isEditingLayout).canBeginEditing
        if can != canBeginEditingLayout { canBeginEditingLayout = can }
    }

    /// Edit layout ends the way Done does (the layout is kept, as autosaved): leaving the page, unticking GDHub ▸ Developer.
    func endEditingLayout() {
        if let edit = layoutEdit, edit.editor.isEditing { edit.lock() }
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
        applyEnginePad()
        reconcileMirror()
    }

    /// The engine's changes of this controller's input (`EngineEvent.inputChanges`). Ignored when nothing is asked for: a late event after the page
    /// went away is not lit.
    func receive(inputChanges entries: [EngineInputEntry]) {
        guard mirrorWanted, pressLights.isUp else { return }
        inputMonitor?.receive(engineInput: entries)         // O7m: the monitor's key lines, while the engine holds the keyboard interface
        pressLights.apply(entries)                          // a key no control owns lights nothing (`EngineInputLive.apply` skips it)
        mapping?.receive(input: entries)                    // "Learn its key…" reads them (a key no control owns, and the presses)
    }

    var inputMirrorWanted: Bool { mirrorWanted }

    /// The engine's status says whether it holds this controller's keyboard interface exclusively (`EngineDeviceStatus.keysExclusive`; nil: it says
    /// nothing, no engine or an older one). The input monitor then reads the keys from the engine's mirror (docs/plans/omega-plan.md, O7m).
    func receive(engineKeysExclusive exclusive: Bool?) {
        inputMonitor?.setEngineHoldsKeys(exclusive == true)
    }

    /// The engine's status says it wants this controller's game pad (Xbox-protocol) interface (`EngineDeviceStatus.padWanted`; nil: it says nothing, no
    /// engine or an older one). The input monitor then does not open that interface and reads the pad from the engine's mirror (docs/plans/omega-plan.md, O7o).
    func receive(enginePadWanted wanted: Bool?) {
        enginePadWanted = wanted == true
        applyEnginePad()
    }

    /// The monitor leaves the game pad interface to the engine only while the engine can be heard: its status says it wants it, the link is up (a
    /// stopped or crashed engine takes the status's age to go stale; the link does not), and a mirror to read the pad from exists.
    private func applyEnginePad() {
        inputMonitor?.setEngineReadsPad(enginePadWanted && engineLinkUp && inputMirror != nil && description.engineRead != nil)
    }

    private func reconcileMirror() {
        let wanted = (pageShown || (stripWanted && appShowsStrip) || (inputMonitor?.wantsEngineInput ?? false))
            && engineLinkUp && inputMirror != nil && description.engineRead != nil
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
        keysStatus?.setController(on: shownController != nil)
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
