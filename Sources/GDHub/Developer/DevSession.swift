import Foundation
import Combine
import os

// The shell around `DevRunCore` (docs/plans/developer-mode-plan.md, "Runner"): it owns the pad reader, the input-path
// control and the timers, feeds the core with what happens, carries out the actions it returns and publishes what the
// views draw. Every rule about *what* a run does lives in the core; this file only connects it to the world.

/// What the instruction box shows. `stampedAt` is when the shell received it: the ring runs from
/// `ringElapsedNs` at that moment to `ringTotalNs`, so a view can animate it without a timer in the model.
struct DevInstruction: Equatable {
    var title = ""
    var detail = ""
    var ringTotalNs: UInt64?
    var ringElapsedNs: UInt64?
    var stampedAt = Date()
    static let empty = DevInstruction()
}

/// One step in the chip strip.
struct DevChip: Identifiable, Equatable {
    enum Status: Equatable { case pending, current, passed, failed, skipped, inconclusive, recorded }
    var index: Int
    var stepId: String
    var title: String
    var controls: [String]
    var status: Status
    /// A pass that does not prove everything it claims: the hiding of a remapped key's own button was not conclusive
    /// ("cannot judge", "not exercised"). The chip is amber.
    var caveat = false
    var id: Int { index }
}

/// One chip row; a `paths` template has one per pass.
struct DevPassChips: Identifiable, Equatable {
    var pass: Int
    var target: DevTarget
    var chips: [DevChip]
    /// The words of a pass that was not run because the driver cannot take the mapping (the row shows "stood down").
    var standDown: String?
    var id: Int { pass }
}

/// One line of the result table.
struct DevResultRow: Identifiable, Equatable {
    var index: Int
    var title: String
    var expected: String
    /// What the pad did, in words (the metrics detail) or the reason a step was skipped.
    var seen: String
    var loss: String
    var onset: String
    var frames: String
    var verdict: DevVerdict?
    var attempts: Int
    /// The sentence under the verdict (the tooltip): what the hiding check found, with a held background item.
    var note: String?
    /// The step passed without proving that the controller's own button was hidden.
    var caveat = false
    var id: Int { index }
    /// The tooltip of the Result cell.
    var help: String { [verdict?.reason, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }
}

@MainActor
final class DevSession: ObservableObject {
    /// The Expected cell of a record step (mockup v7): nothing is expected, nothing is judged.
    static let recordExpected = "—"
    /// The Expected cell of a step on an untouched paddle or SAX key.
    static let builtInEchoExpected = "one pad item per press (the controller's profile decides)"
    /// The tooltip of the grey "stood down" chip of a Driver pass that was not run.
    static let standDownChipHelp = "Driver pass not run: this driver version cannot take this mapping, so the App drove the controller for the whole run."

    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "devmode")
    static let lastTemplateKey = "devLastTemplate"
    /// What Start says on the Envision's page for a listening row: it listens to a controller GDHub cannot decode, on that controller's page.
    static let listeningElsewhereBlock = "A listening row runs on the page of a controller GDHub cannot decode yet"
    /// What Start says on a listed controller for a row that has to decode its input.
    static let cannotDecodeBlock = "GDHub cannot decode this controller yet; only its listening rows can run"
    static let lastTargetKey = "devLastTarget"

    // MARK: Published surface

    /// The runner's state (idle until the first Start).
    @Published private(set) var state: DevRunCore.State = .idle
    /// True from Start until the run has finished (paused counts). The Driver ▸ Input path menu is disabled while it is.
    @Published private(set) var isRunning = false
    @Published private(set) var isPaused = false
    /// True between "hands still" and the first movement: the box says Go.
    @Published private(set) var isGo = false
    @Published private(set) var instruction = DevInstruction.empty
    /// How the drawing marks each control (wanted, linked, verdict colours, rest outline).
    @Published private(set) var highlights: [String: DevHighlight] = [:]
    /// The live strip, refreshed at most 4 times a second.
    @Published private(set) var live: DevLiveStats?
    @Published private(set) var chips: [DevPassChips] = []
    /// Results per pass, in step order (steps not reached are missing).
    @Published private(set) var passResults: [[DevStepResult]] = []
    /// The table of the last pass.
    @Published private(set) var rows: [DevResultRow] = []
    @Published private(set) var lastReportURL: URL?
    @Published private(set) var lastReport: DevRunReport?
    /// Plain information: what was restored, why a run stopped, why Start is disabled.
    @Published private(set) var hint: String?
    /// Something went wrong (a report could not be written).
    @Published private(set) var error: String?
    @Published private(set) var prompt: DevPrompt?
    @Published private(set) var matchedCount = 0
    /// The decoded state of the virtual pad, for the purple overlay (nil until the reader has seen the pad).
    @Published private(set) var padState: PadDecodedState?
    @Published private(set) var currentStepIndex: Int?
    @Published private(set) var currentPass = 0
    /// Back goes to the previous step; false = it restarts this one ("Restart step").
    @Published private(set) var canGoToPreviousStep = false
    /// The question on screen (its buttons, whether it is the consent ask, its limit); nil while no question is open.
    @Published private(set) var ask: DevRunCore.AskInfo?
    /// The run changes the controller (its template has controller ops) or holds the engine's test profiles or keys test: no re-run and no
    /// "Re-run failed" after it (Back stays).
    @Published private(set) var usesController = false
    /// The step on hand takes no pause (ops in flight, a question, the power step).
    @Published private(set) var isDialogueStep = false
    /// The run is over and the controller is being given back; the report is written when that is done.
    @Published private(set) var isRestoring = false
    /// The run (or the last one) listens to a controller GDHub cannot decode: the page shows the step's words instead of a drawing.
    @Published private(set) var isListeningRun = false

    // Choices.
    @Published private(set) var targets: [DevTarget] = []
    @Published var selectedTarget: DevTarget? {
        didSet { if let t = selectedTarget, t != oldValue { defaults.set(t.rawValue, forKey: Self.lastTargetKey) }; updateStartBlock() }
    }
    @Published private(set) var templates: [DevTemplateEntry] = []
    @Published var selectedTemplateID: String? {
        didSet { if let id = selectedTemplateID, id != oldValue { defaults.set(id, forKey: lastTemplateDefaultsKey) }; updateStartBlock() }
    }
    /// Why Start is disabled; nil = it can start.
    @Published private(set) var startBlockReason: String?

    var canStart: Bool { startBlockReason == nil && !isRunning && !isStarting }
    /// A run that needs the controller is asking the takeover guard (on its own actor) for a lease; no second start meanwhile.
    @Published private(set) var isStarting = false
    var selectedEntry: DevTemplateEntry? { templates.first { $0.id == selectedTemplateID } }
    /// Template problems to show in the hint (errors first).
    var templateProblems: [String] { selectedEntry?.problems ?? [] }
    /// The selected template's notes, whole (empty when it has none).
    var templateNotes: String { selectedEntry?.template?.notes ?? "" }
    var backLabel: String { canGoToPreviousStep ? "Back" : "Restart step" }
    /// The words of "Driven by" for a listening row (purple, like `pathsNote`).
    static let listeningOnlyNote = "Listening only"
    /// "Runs on: Engine → Driver LIVE" for a `paths` template (the target picker is read-only then); nil otherwise.
    var pathsNote: String? {
        // A listening row (and a listed controller's whole mode) switches no input path: nothing to pick, nothing put back.
        if listedHost != nil || selectedEntry?.template?.isListening == true { return Self.listeningOnlyNote }
        guard let paths = selectedEntry?.template?.paths, !paths.isEmpty else { return nil }
        return "Runs on: " + paths.compactMap { DevTarget(templatePath: $0)?.displayName }.joined(separator: " → ")
    }
    var finishedWithResults: Bool { if case .finished = state { return true } else { return false } }
    /// The steps the core runs, resolved against the mapping (titles and expectations for the views).
    var resolvedSteps: [DevResolvedStep] { core.setupSteps }

    // MARK: Plumbing

    /// The Envision's device. nil for a listed controller's session: every use of it below is optional, so a listed host reads
    /// "nothing" (no layout, no mapping, no frames, no taps) without a second code path.
    private weak var device: EnvisionProDevice?
    /// The listed controller a session belongs to (the page of a device GDHub cannot decode yet); nil for the Envision's session.
    private weak var listedHost: ListedDevice?
    /// The controller the session is for (a `DeviceRegistry` id) and its display name (the picker's first section).
    let deviceID: String
    let deviceName: String
    var isListed: Bool { listedHost != nil }
    private let driver: DriverManager
    private let reader: VirtualPadReader
    private let pathControl: DevInputPathControlling
    private let volumeObserver: VolumeObserving
    private let defaults: UserDefaults
    private var core = DevRunCore()
    private var subscriptions = Set<AnyCancellable>()
    private var pumpTask: Task<Void, Never>?
    private var generation = 0
    private var cursor: UInt64 = 0
    private var snapshot: DevPathSnapshot?
    private var markerWritten = false
    private var wroteAnyPath = false
    private var restoreNote: String?
    private var setup: DevRunSetup?
    private var lastIdentityCheck: UInt64 = 0
    private var matchedTask: Task<Void, Never>?
    private var closed = false
    private var volumeWatching = false
    private var tapsOn = false
    /// The run's hold on the controller's own channel; only a template with controller ops has one. The local lease in in-app mode, the
    /// one the engine holds for this app's link connection in engine mode (C3b).
    private var lease: DevControllerLeasing?
    /// Every call into the lease (and the start's `begin`) goes through one serial chain: consent, then the next step's ops, then
    /// the restore and the end reach the controller's actor in the order the run core emitted them. A plain `Task` per call
    /// would not keep that order.
    private var leaseTail: Task<Void, Never>?
    /// The start's lease request, while it is pending (tests wait for it).
    private var startTask: Task<Void, Never>?
    /// Set when the restore begins: a step's op list that is still being worked through sends nothing more (an op queued after
    /// the restore would change the controller again once it had been given back).
    private var opsCutOff = false
    /// The run began the engine's test profiles (`testSet`) and has not ended them (`testSetEnd`, the run's end).
    private var testSetOn = false
    /// The run published a trial pad (`padTrial`) and has not put the earlier one back (`padTrialEnd`, Back past the publish step, the run's end).
    private var padTrialOn = false
    /// The run switched keys off on a receiver (`keyMute`: the controller's id) and has not put them back (`keyMuteEnd`, Back past the step, Stop, the run's end,
    /// the app closing). Not a controller operation: a Mac setting, cleared by the engine as well when the connection ends.
    private var keyMuteDevice: String?
    /// K1b (docs/plans/omega-keys-driver-plan.md): the run armed the receiver-keys driver (`keysProbeArm`) and has not disarmed it. Armed
    /// only changes what the NEXT link of the receiver does, and the run puts it back (disarms) at its end, on Stop and when the app closes.
    private var keysProbeArmed = false
    /// What the template's `keysProbe…` ops talk to: the real keys-driver client, or a fake in tests.
    var keysProbeRunner = DevKeysProbeRunner()
    /// Where templates are read from and reports go; nil = the support folder (tests pass their own).
    private let templateFolder: URL?
    private let reportDirectory: URL?
    /// A listening run's tap and USB watcher: made at Start, closed at the end, at Stop and at termination, and nowhere else. The
    /// factories are the real ones; the unit tests pass fakes. `nextRawSource` keeps interface numbers unique over the session's re-runs.
    private let rawTapFactory: @MainActor (DevMatch, Int) -> DevRawTapping
    private let usbWatcherFactory: @MainActor (Int) -> DevUSBWatching
    /// The listener of USB interfaces that have no HID side (a template's `match.usbInterfaces`): made with the tap, closed with it.
    private let usbInterfaceTapFactory: @MainActor (DevMatch, Int) -> DevUSBInterfaceTapping
    /// The sound-device watch of a run whose template has `watchAudio`: made and closed with the tap, nowhere else.
    private let audioWatcherFactory: @MainActor () -> DevAudioWatching
    /// Where a run of a template with `watchPad` reads what the registry says about GDHub's pad (registry only; the tests pass a fake).
    var padRegistryReader: DevPadRegistryReading = DevPadRegistryReader()
    /// Where a run of a template with `watchUSBHolders` reads who holds a USB interface (registry only; the tests pass a fake).
    private let usbHolderRegistry: DevUSBHolderRegistry
    private var rawTap: DevRawTapping?
    private var usbWatcher: DevUSBWatching?
    private var usbInterfaceTap: DevUSBInterfaceTapping?
    private var nextUSBSource = DevUSBInterfaceTap.firstSource
    private var audioWatcher: DevAudioWatching?
    private var nextRawSource = 0

    init(device: EnvisionProDevice, driver: DriverManager, reader: VirtualPadReader = VirtualPadReader(),
         pathControl: DevInputPathControlling = DevInputPathControl(), defaults: UserDefaults = .standard,
         volumeObserver: VolumeObserving = CoreAudioVolumeObserver(), templateFolder: URL? = nil, reportDirectory: URL? = nil) {
        self.device = device
        self.deviceID = DeviceRegistry.envisionID
        self.deviceName = DeviceRegistry.envision.displayName
        self.driver = driver
        self.reader = reader
        self.pathControl = pathControl
        self.volumeObserver = volumeObserver
        self.defaults = defaults
        self.templateFolder = templateFolder
        self.reportDirectory = reportDirectory
        self.rawTapFactory = { DevRawTap(match: $0, firstSource: $1) }
        self.usbWatcherFactory = { DevUSBWatcher(vendorId: $0) }
        self.usbInterfaceTapFactory = { DevUSBInterfaceTap(match: $0, backend: DevUSBHostBackend(), firstSource: $1) }
        self.audioWatcherFactory = { DevAudioWatcher(backend: CoreAudioReadOnlyBackend()) }
        self.usbHolderRegistry = DevUSBRegistryHolders()
        reader.open()
        reloadTemplates()
        refreshTargets()
        subscribe()
    }

    /// The session of a listed controller's page. It has no layout, mapping, frames or taps; it never opens the pad reader and never
    /// touches the input path, and it reads the driver only to know the build for a report. Its picker is that controller's rows only.
    init(listed: ListedDevice, driver: DriverManager, defaults: UserDefaults = .standard, templateFolder: URL? = nil,
         reportDirectory: URL? = nil, pathControl: DevInputPathControlling = DevInputPathControl(),
         rawTapFactory: (@MainActor (DevMatch, Int) -> DevRawTapping)? = nil,
         usbWatcherFactory: (@MainActor (Int) -> DevUSBWatching)? = nil,
         usbInterfaceTapFactory: (@MainActor (DevMatch, Int) -> DevUSBInterfaceTapping)? = nil,
         audioWatcherFactory: (@MainActor () -> DevAudioWatching)? = nil,
         usbHolderRegistry: DevUSBHolderRegistry? = nil) {
        self.listedHost = listed
        self.deviceID = listed.id
        self.deviceName = listed.displayName
        self.driver = driver
        self.reader = VirtualPadReader()            // never opened: this session reads no pad
        self.pathControl = pathControl              // never used: a listening row switches no path
        self.volumeObserver = CoreAudioVolumeObserver()
        self.defaults = defaults
        self.templateFolder = templateFolder
        self.reportDirectory = reportDirectory
        self.rawTapFactory = rawTapFactory ?? { DevRawTap(match: $0, firstSource: $1) }
        self.usbWatcherFactory = usbWatcherFactory ?? { DevUSBWatcher(vendorId: $0) }
        self.usbInterfaceTapFactory = usbInterfaceTapFactory ?? { DevUSBInterfaceTap(match: $0, backend: DevUSBHostBackend(), firstSource: $1) }
        self.audioWatcherFactory = audioWatcherFactory ?? { DevAudioWatcher(backend: CoreAudioReadOnlyBackend()) }
        self.usbHolderRegistry = usbHolderRegistry ?? DevUSBRegistryHolders()
        reloadTemplates()
    }

    private func subscribe() {
        if let device {
            // The engine's hold status: a template with `requires.hold` needs it on (Start's block), and a run of one records it.
            device.$hold.removeDuplicates().sink { [weak self] hold in
                MainActor.assumeIsolated {
                    self?.send(.hold(DevHoldStatus(hold)))
                    self?.updateStartBlock()
                }
            }.store(in: &subscriptions)
            device.$keysAllowed.removeDuplicates().sink { [weak self] _ in
                MainActor.assumeIsolated { self?.updateStartBlock() }
            }.store(in: &subscriptions)
            device.$status.removeDuplicates().sink { [weak self] status in
                MainActor.assumeIsolated { self?.send(.controllerActive(status == .active)) }
            }.store(in: &subscriptions)
        }
        driver.$tapStatus.sink { [weak self] report in
            MainActor.assumeIsolated { self?.send(.status(report)) }
        }.store(in: &subscriptions)
        driver.$engineStatus.map { $0.isRunning ? $0.pid.map { Int($0) } : nil }.removeDuplicates().sink { [weak self] pid in
            MainActor.assumeIsolated {
                self?.send(.enginePid(pid))
                self?.refreshTargets()
            }
        }.store(in: &subscriptions)
        driver.$mode.removeDuplicates().sink { [weak self] mode in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshTargets()
                if mode != .engine, self.isRunning, self.core.setupSteps.isEmpty == false, self.selectedTargetIsPathBased {
                    self.send(.abort("the GUI left engine mode during the run"))
                }
            }
        }.store(in: &subscriptions)
        reader.$matchedCount.removeDuplicates().sink { [weak self] n in
            MainActor.assumeIsolated { self?.readerMatchedChanged(n) }
        }.store(in: &subscriptions)
    }

    private var selectedTargetIsPathBased: Bool { setup.map { $0.target != .inApp } ?? false }

    /// Switches the mode off for good: stops a run (report written, path restored), closes the reader.
    func shutDown() {
        if core.isRunning { send(.stop) }
        endTestSetIfHeld()
        endPadTrialIfHeld()
        endKeyMuteIfHeld()
        endKeysProbeIfArmed()
        endKeysPathIfDriver()
        closed = true
        pumpTask?.cancel()
        matchedTask?.cancel()
        subscriptions.removeAll()
        device?.frameTap = nil
        device?.profileSlotTap = nil
        stopVolumeWatch()
        stopListening()
        if listedHost == nil { reader.close() }
    }

    // MARK: Choices

    /// Where the last chosen row is remembered: the Envision's key as it always was, one per listed controller.
    private var lastTemplateDefaultsKey: String {
        deviceID == DeviceRegistry.envisionID ? Self.lastTemplateKey : Self.lastTemplateKey + "." + deviceID
    }

    func reloadTemplates() {
        if listedHost != nil {
            // The listed controller's rows; "Every controller" rows are checked against the Envision's layout, the one GDHub can decode.
            templates = DevTemplates.load(device: deviceID, folder: templateFolder, layout: ControlLayout.loadFromBundle())
        } else if let layout = device?.layout {
            templates = DevTemplates.load(device: deviceID, folder: templateFolder, layout: layout,
                                          hardware: device?.takeoverForDeveloper?.hardware ?? .bundled, lights: device?.lights ?? .bundled)
        } else {
            templates = []
            selectedTemplateID = nil
            return
        }
        let wanted = selectedTemplateID ?? defaults.string(forKey: lastTemplateDefaultsKey)
        if let wanted, templates.contains(where: { $0.id == wanted }) {
            if selectedTemplateID != wanted { selectedTemplateID = wanted }
        } else {
            selectedTemplateID = templates.first(where: \.isRunnable)?.id ?? templates.first?.id
        }
        updateStartBlock()
    }

    private func refreshTargets() {
        switch driver.mode {
        case .inApp:
            targets = [.inApp]
        case .engine:
            targets = driver.runningEnginePid != nil ? [.engine, .shadow, .driver] : []
        case .displayOnly:
            targets = []
        }
        if let t = selectedTarget, targets.contains(t) {
            // keep
        } else if let stored = defaults.string(forKey: Self.lastTargetKey).flatMap(DevTarget.init(rawValue:)), targets.contains(stored) {
            selectedTarget = stored
        } else {
            selectedTarget = targets.first
        }
        updateStartBlock()
    }

    private func updateStartBlock() {
        startBlockReason = computeStartBlock()
    }

    /// Why a template that asks the controller for something cannot run in this copy, or nil. In-app mode needs the local takeover; engine
    /// mode asks the engine over the link (the lease source says when the engine would refuse this copy: only the installed app may
    /// change the controller); a display-only copy has no way.
    static func controllerChannelBlock(mode: GUIMode, hasTakeover: Bool, leases: DevLeaseSource? = nil) -> String? {
        switch mode {
        case .inApp:
            return hasTakeover ? nil : "This copy of GDHub has no way to reach the controller's own channel."
        case .engine:
            guard let leases else { return "This copy of GDHub has no link to the background engine, which holds the controller's own channel." }
            return leases.startBlock
        case .displayOnly:
            return "This copy of GDHub has no way to reach the controller's own channel."
        }
    }

    /// Where a lease comes from: the link to the engine in engine mode, else the local takeover.
    private var engineLeases: DevLeaseSource? { driver.mode == .engine ? device?.developerLeaseSource : nil }

    private func computeStartBlock() -> String? {
        if listedHost != nil { return computeListedStartBlock() }
        switch driver.mode {
        case .displayOnly: return "This is a display-only copy of GDHub: the engine belongs to another copy."
        case .engine: if driver.runningEnginePid == nil { return "Engine not running" }
        case .inApp: break
        }
        guard selectedTarget != nil else { return "No target to record on" }
        guard let entry = selectedEntry else { return "No template selected" }
        guard let template = entry.template else { return entry.errors.first ?? "The template cannot be read" }
        if !entry.errors.isEmpty { return entry.errors[0] }
        // A listening row belongs to a listed controller's page; the Envision's session never runs one.
        if template.isListening { return Self.listeningElsewhereBlock }
        if template.paths != nil, driver.mode == .inApp {
            return "This template switches who drives the controller, which needs the background engine; in-app mode has none."
        }
        guard let device, let layout = device.layout else { return "No controller layout loaded" }
        if let why = DevRequirementCheck.holdBlock(template: template, hold: device.hold, mode: driver.mode) { return why }
        if let why = DevRequirementCheck.engineBlock(template: template, mode: driver.mode, linked: device.developerEngine != nil) { return why }
        if let why = DevRequirementCheck.keysBlock(template: template, keysAllowed: device.keysAllowed, mode: driver.mode) { return why }
        if template.hasControllerOps {
            if let why = Self.controllerChannelBlock(mode: driver.mode, hasTakeover: device.takeoverForDeveloper != nil,
                                                     leases: device.developerLeaseSource) { return why }
            // A step skipped for the mapping would leave its questions unasked: every `requires.mapping` has to be met.
            if let why = DevRequirementCheck.controllerStartBlock(template: template, mapping: device.mapping, layout: layout) { return why }
        }
        // Every step would be skipped for the mapping: nothing to record, so say what to set first.
        return DevRequirementCheck.startBlock(template: template, mapping: device.mapping, layout: layout)
    }

    /// A listed controller's session reads nothing of the engine, the path or the pad, so only the row decides: a listening row can run
    /// (it reads the raw tap), any other row has to decode the controller's input, which GDHub cannot do yet.
    private func computeListedStartBlock() -> String? {
        guard let entry = selectedEntry else { return "No template selected" }
        guard let template = entry.template else { return entry.errors.first ?? "The template cannot be read" }
        if !entry.errors.isEmpty { return entry.errors[0] }
        if template.isListening, template.deviceID == deviceID {
            // The key silence's check asks the engine over the link: only the installed GDHub with its background engine can run it.
            return DevRequirementCheck.engineBlock(template: template, mode: driver.mode, linked: listedHost?.developerEngine != nil)
        }
        return Self.cannotDecodeBlock
    }

    func restartEngine() { driver.restartEngine() }

    // MARK: Controls

    func start() {
        guard !isRunning, !isStarting else { return }
        updateStartBlock()
        if let why = startBlockReason { hint = why; return }
        if listedHost != nil {
            if let template = selectedEntry?.template { launchListening(template: template) }
            return
        }
        guard let device, let layout = device.layout, let target = selectedTarget,
              let template = selectedEntry?.template else { return }
        // A template that asks the controller for something runs under a lease of the takeover guard. Without one the run does
        // not start, and the bar says why (another run, another copy, a controller not yet given back). The guard is on its own
        // actor, so the answer comes later: the session says "Starting…" and takes no second start meanwhile.
        guard template.hasControllerOps else {
            launch(device: device, layout: layout, target: target, template: template, lease: nil)
            return
        }
        let engineSource = engineLeases
        let takeover = device.takeoverForDeveloper
        guard engineSource != nil || takeover != nil else {
            hint = "This copy of GDHub has no way to reach the controller's own channel."
            return
        }
        isStarting = true
        hint = "Starting…"
        startTask = leaseJob { [weak self] in
            let early: @Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void = { [weak self] reason, result in
                // In-app: on the controller's actor; engine mode: on the link's queue. The main queue is FIFO: this lands before anything
                // the same restore's caller does next on main (the Cmd-Q gate's reply), so the report is written before the app is let go.
                let words = DevControllerOps.words(reason)
                let record = DevControllerRestoreRecord(result)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.send(.restoredEarly(reason: words, record)) }
                }
            }
            let granted: DevControllerLeasing
            if let engineSource {
                switch await engineSource.begin(owner: "developer run", onRestoredEarly: early) {
                case .refused(let why): self?.startRefused(why); return
                case .granted(let l): granted = l
                }
            } else if let takeover {
                if let why = await takeover.beginRefusal { self?.startRefused(why); return }
                guard let l = await takeover.begin(owner: "developer run", onRestoredEarly: early) else {
                    self?.startRefused(await takeover.beginRefusal ?? "The controller is not available for this run.")
                    return
                }
                granted = l
            } else { return }
            let l = granted
            guard let self, !self.closed, !self.isRunning else { await l.end(); self?.isStarting = false; return }
            self.isStarting = false
            self.hint = nil
            self.launch(device: device, layout: layout, target: target, template: template, lease: l)
        }
    }

    private func startRefused(_ why: String) {
        isStarting = false
        hint = why
    }

    /// Waits for a pending start's lease request (the owner's click returns at once; tests wait here).
    func waitForStart() async { await startTask?.value }

    /// Runs `work` after every earlier lease job has finished.
    @discardableResult
    private func leaseJob(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = leaseTail
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        leaseTail = task
        return task
    }

    /// Waits until every lease call made so far has reached the controller's actor and come back (tests, and a caller that must
    /// not go on before the hold is given up).
    func waitForLeaseCalls() async { await leaseTail?.value }

    /// The rest of a start, once the lease (if the template needs one) is held.
    private func launch(device: EnvisionProDevice, layout: ControlLayout, target: DevTarget, template: DevTemplate, lease newLease: DevControllerLeasing?) {
        error = nil
        hint = nil
        restoreNote = nil
        lastReportURL = nil
        lastReport = nil
        core = DevRunCore()
        wroteAnyPath = false
        let mapping = device.mapping
        let steps = DevResolvedStep.resolve(template: template, mapping: mapping, layout: layout, lights: device.lights)
        let held = reader.heldSnapshot()
        cursor = held.seq
        let now = LatencyMeter.nowNs()
        var s = DevRunSetup(target: target, template: template, steps: steps, mapping: mapping,
                            allControlIDs: layout.controlsByOrder.map(\.id), header: makeHeader(template: template, mapping: mapping),
                            startedAt: Date(), t0Ns: now, nowNs: now, padSeed: held.state)
        s.header.readerMatched = reader.matchedCount
        // The profile slot as the app last read it, named from the lights description (no read is made for the run).
        let profile = device.lights.profile
        s.profileSlotNames = profile?.slots.map(\.name) ?? []
        s.profileButton = profile?.button
        if template.underHold == true { s.holdAtStart = DevHoldStatus(device.hold) }
        s.keyTableIndexes = (device.takeoverForDeveloper?.hardware ?? .bundled).keyTable?.keys ?? [:]
        if let slot = device.lastProfileSlot, s.profileSlotNames.indices.contains(slot) {
            s.header.profileAtStart = slot
            s.header.profileName = s.profileSlotNames[slot]
        }
        setup = s
        lease = newLease
        testSetOn = false
        padTrialOn = false
        keyMuteDevice = nil
        keysProbeArmed = false
        keysProbeRunner.reset()
        newLease?.markRunStart(atNs: now)               // engine mode: an op's tMs counts from the run's t0
        opsCutOff = false
        feedCurrentInputs()
        send(.start(s))
        // The core can refuse a start (a template with ops and a step skipped for the mapping): give the controller back.
        if !core.isRunning {
            endLease()
            hint = "The run did not start."
        }
    }

    /// The start of a listening run on a listed controller's page. No layout, mapping, pad reader, input path or lease is involved: the
    /// core is told the run listens (its target is `.inApp`, which arms and snapshots nothing), and the taps open when it says capture.
    private func launchListening(template: DevTemplate) {
        error = nil
        hint = nil
        restoreNote = nil
        lastReportURL = nil
        lastReport = nil
        core = DevRunCore()
        let mapping = ControlMapping()
        let now = LatencyMeter.nowNs()
        var s = DevRunSetup(target: .inApp, template: template, steps: DevResolvedStep.listening(template: template), mapping: mapping,
                            header: makeHeader(template: template, mapping: mapping), startedAt: Date(), t0Ns: now, nowNs: now)
        if template.watchPad == true { s.padRegistry = DevPadRegistry.sampler(padRegistryReader) }
        if let match = template.match, let watch = template.watchUSBHolders, !watch.isEmpty {
            s.usbHolders = DevUSBHolders.sampler(registry: usbHolderRegistry, match: match, watch: watch)
        }
        setup = s
        send(.start(s))
        if !core.isRunning { hint = "The run did not start." }
    }

    /// Opens the raw tap and the USB watcher for the run's template, and feeds what they say to the core. Only a listening run calls it.
    private func startListening() {
        guard rawTap == nil, let match = setup?.template.match else { return }
        let tap = rawTapFactory(match, nextRawSource)
        tap.onInterface = { [weak self] change, t in
            // Interface numbers stay unique over the session's re-runs: the next tap starts where this one stopped.
            if case .attached(let info) = change {
                self?.nextRawSource = max(self?.nextRawSource ?? 0, info.src + 1)
                self?.audioWatcher?.addProductName(info.productString)
            }
            self?.send(.deviceInterface(change, tNs: t))
        }
        tap.onReport = { [weak self] src, id, bytes, t in self?.send(.deviceReport(src: src, id: id, bytes: bytes, tNs: t)) }
        rawTap = tap
        let watcher = usbWatcherFactory(match.vendorId)
        watcher.onObservation = { [weak self] o, t in
            if match.productIds.contains(o.productId), let name = o.productString { self?.audioWatcher?.addProductName(name) }
            self?.send(.usbObservation(o, tNs: t))
        }
        usbWatcher = watcher
        // The sound devices are read first, so their values at the start are the values before anything is pressed.
        if setup?.template.watchAudio == true {
            let audio = audioWatcherFactory()
            audio.onDevices = { [weak self] blocks, t in self?.send(.audioDevices(blocks, tNs: t)) }
            audio.onChange = { [weak self] e, t in self?.send(.audioChange(e, tNs: t)) }
            audioWatcher = audio
            audio.start()
        }
        watcher.start()
        tap.start()
        // The USB interfaces a template lists (the ones with no HID side) are read by their own listener, with interface numbers of their own.
        if match.usbInterfaces?.isEmpty == false {
            let usbTap = usbInterfaceTapFactory(match, nextUSBSource)
            usbTap.onInterface = { [weak self] change, t in
                if case .attached(let info) = change { self?.nextUSBSource = max(self?.nextUSBSource ?? 0, info.src + 1) }
                self?.send(.deviceInterface(change, tNs: t))
            }
            usbTap.onReport = { [weak self] src, id, bytes, t in self?.send(.deviceReport(src: src, id: id, bytes: bytes, tNs: t)) }
            usbTap.onNote = { [weak self] text, t in self?.send(.deviceNote(text, tNs: t)) }
            usbInterfaceTap = usbTap
            usbTap.start()
        }
    }

    /// Where the interface lease comes from: the listed controller's page in engine mode (the engine reads the controller's Xbox-protocol
    /// interface itself and holds it). Set by the app in engine mode only; nil in the other modes, where nothing holds it.
    private var interfaceLeaseSource: DevInterfaceLeasing? { listedHost?.developerInterfaceLease }
    private var interfaceLeased = false
    private var interfaceLeaseGeneration = 0
    /// What the lease names: the listed controller's id and the number of its Xbox-protocol interface (-1: the one the engine reads).
    private var interfaceLeaseTarget: (device: String, interface: Int) { (deviceID, listedHost?.description.engineRead?.xinputInterfaceNumber ?? -1) }

    /// The start of a listening run's capture. A template whose match lists `usbInterfaces` first asks the engine, over the link, to let go of
    /// that interface (a read-only interface lease: no controller operation, no consent); the taps open only after the answer. A run that
    /// ends, is stopped or goes Back before the answer gives the interface back when it comes.
    private func beginListeningCapture() {
        guard let source = interfaceLeaseSource, setup?.template.match?.usbInterfaces?.isEmpty == false, !interfaceLeased else {
            startListening()
            return
        }
        interfaceLeaseGeneration += 1
        let generation = interfaceLeaseGeneration
        let target = interfaceLeaseTarget
        Task { @MainActor [weak self] in
            let refusal = await source.release(device: target.device, interface: target.interface)
            guard let self, self.interfaceLeaseGeneration == generation, !self.closed else {
                if refusal == nil { source.takeBack(device: target.device, interface: target.interface) }
                return
            }
            if refusal == nil {
                self.interfaceLeased = true
            } else {
                self.send(.deviceNote("The engine did not let go of the Xbox-protocol interface (\(refusal ?? "")); the row reads it only if nothing holds it.", tNs: LatencyMeter.nowNs()))
            }
            self.startListening()
        }
    }

    /// Closes the tap and the watcher (the end of the run, Stop, termination). Safe to call when they are closed. The interface the engine let
    /// go of is given back after the taps are closed.
    private func stopListening() {
        interfaceLeaseGeneration += 1                      // an answer that has not come yet is for a run that is over
        defer {
            if interfaceLeased, let source = interfaceLeaseSource {
                interfaceLeased = false
                source.takeBack(device: interfaceLeaseTarget.device, interface: interfaceLeaseTarget.interface)
            }
        }
        if let tap = rawTap {
            tap.stop()
            tap.onInterface = nil
            tap.onReport = nil
        }
        rawTap = nil
        if let usbTap = usbInterfaceTap {
            usbTap.stop()
            usbTap.onInterface = nil
            usbTap.onReport = nil
            usbTap.onNote = nil
        }
        usbInterfaceTap = nil
        usbWatcher?.stop()
        usbWatcher?.onObservation = nil
        usbWatcher = nil
        audioWatcher?.stop()
        audioWatcher?.onDevices = nil
        audioWatcher?.onChange = nil
        audioWatcher = nil
    }

    /// Whether the listening tap is open now (the unit tests ask).
    var isListeningTapOpen: Bool { rawTap != nil }
    /// Whether the USB-interface listener is open now (the unit tests ask).
    var isUSBInterfaceTapOpen: Bool { usbInterfaceTap != nil }
    /// Whether the sound-device watch is open now (the unit tests ask).
    var isAudioWatchOpen: Bool { audioWatcher != nil }

    /// The run's hold on the controller is over (after the report is written, or when a start was refused).
    private func endLease() {
        guard let l = lease else { return }
        lease = nil
        leaseJob { await l.end() }
    }

    func pause() { send(.pause) }
    func resume() { send(.resume) }
    func back() { send(.back) }
    func skip() { send(.skip) }
    func stop() {
        // K2d: Stop stops the lease's renewal and puts the keys switch back to shared at once, not only when the run's end comes round.
        keysProbeRunner.stopRenewing()
        endKeysPathIfDriver()
        send(.stop)
    }
    /// The owner's answer to the open question (one of `ask.choices`). Only "Go on" on the consent ask lets the run change the controller.
    func answer(_ choice: String) { send(.answer(choice)) }
    /// The owner's own words for the open question.
    func answerTyped(_ text: String) { send(.typedAnswer(text)) }
    /// The owner began typing (the first character, or "Something else" pressed).
    func typingStarted() { send(.typingStarted) }
    func answerRunAnyway() { send(.runAnyway) }
    func cancelPrompt() { send(.cancelSwitch) }

    /// Runs one finished step again, on the path of its pass (the last pass unless `pass` says otherwise).
    func rerun(index: Int, pass: Int? = nil) {
        guard !isRunning, finishedWithResults, startBlockReason == nil, !core.rerunBlocked else { return }
        prepareForRerun()
        send(.rerun(index, pass: pass))
    }

    /// Runs every step that ended red or amber again.
    func rerunFailed(pass: Int? = nil) {
        guard !isRunning, finishedWithResults, startBlockReason == nil, !core.rerunBlocked else { return }
        prepareForRerun()
        send(.rerunFailed(pass: pass))
    }

    /// After a stopped run: runs the steps it did not finish and keeps the rest of its results.
    func continueRun(pass: Int? = nil) {
        guard !isRunning, finishedWithResults, startBlockReason == nil, !core.rerunBlocked else { return }
        prepareForRerun()
        send(.continueRun(pass: pass))
    }

    /// The steps "Continue" would run (empty when there is nothing to continue).
    func unfinishedSteps(pass: Int? = nil) -> [Int] { core.unfinishedSteps(pass: pass ?? shownPass) }

    /// The pass the table and a re-run use: the last, or the App pass when the Driver pass stood down.
    private var shownPass: Int { core.shownPass }

    /// How many steps of `pass` (default: the shown one) a re-run would repeat.
    func failedCount(pass: Int? = nil) -> Int {
        let p = pass ?? shownPass
        guard passResults.indices.contains(p) else { return 0 }
        return passResults[p].filter {
            switch DevRunCore.latestVerdict($0) {
            case .fail?, .inconclusive?, .invalid?: return true
            default: return false
            }
        }.count
    }

    /// Cmd-Q: synchronous. The report is written and the path put back before this returns.
    func finishForTermination() {
        endKeyMuteIfHeld()                             // the keys the run switched off are put back (the engine does it when the link ends too)
        endKeysProbeIfArmed(wait: true)
        endKeysPathIfDriver()
        guard core.isRunning else { return }
        send(.terminate)
    }

    private func prepareForRerun() {
        error = nil
        hint = nil
        restoreNote = nil
        wroteAnyPath = false
        if listedHost != nil { return }                     // a listening run feeds nothing of the pad
        drainReader()
        feedCurrentInputs()
        send(.profileSlot(device?.lastProfileSlot, tNs: LatencyMeter.nowNs()))
    }

    private func feedCurrentInputs() {
        send(.enginePid(driver.runningEnginePid.map { Int($0) }))
        send(.status(driver.tapStatus))
        send(.controllerActive(device?.status == .active))
        send(.readerMatched(reader.matchedCount))
    }

    // MARK: Events in

    private func send(_ event: DevRunCore.Event) {
        guard !closed || core.isRunning else { return }
        let before = core.state
        let actions = core.handle(event, now: LatencyMeter.nowNs())
        perform(actions)
        if core.isRunning, core.state != before { armPump() }
        if !actions.isEmpty || core.state != before { publishDerived() }
    }

    private func onFrame(_ frame: GamepadFrame, _ tNs: UInt64) {
        send(.frame(frame, tNs: tNs))
    }

    private func readerMatchedChanged(_ n: Int) {
        matchedCount = n
        matchedTask?.cancel()
        if n == 1 || !core.isRunning {
            send(.readerMatched(n))
            return
        }
        // The pad is destroyed and made again on an identity switch, and a pad can appear before the old one is gone:
        // only a count that stays for a moment pauses the run.
        matchedTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, self.reader.matchedCount == n else { return }
            self.send(.readerMatched(n))
        }
    }

    // MARK: Timers

    private func armPump() {
        pumpTask?.cancel()
        generation += 1
        let gen = generation
        pumpTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let ms = self?.pumpStep(generation: gen) else { return }
                try? await Task.sleep(nanoseconds: ms * 1_000_000)
                // Every wake-up checks (in `pumpStep`) that it still belongs to the phase it was made for.
            }
        }
    }

    /// One wake-up: nil when this Task's phase is over, else the milliseconds to sleep.
    private func pumpStep(generation gen: Int) -> UInt64? {
        guard generation == gen, core.isRunning else { return nil }
        pumpOnce()
        return generation == gen ? pumpIntervalMs : nil
    }

    private var pumpIntervalMs: UInt64 {
        switch core.state {
        case .step(_, let phase): return phase == .ready ? 20 : 10
        default: return 100
        }
    }

    private func pumpOnce() {
        // A listed controller's session never touches the pad reader.
        if listedHost == nil { drainReader() }
        let now = LatencyMeter.nowNs()
        if listedHost == nil, now &- lastIdentityCheck > 1_000_000_000 {
            lastIdentityCheck = now
            reader.reopenIfIdentityChanged()
        }
        send(.tick(now))
    }

    private func drainReader() {
        let d = reader.drain(after: cursor)
        cursor = d.lastSeq
        if d.lost { hint = "The pad reader's buffer overflowed; some reports were lost." }
        guard !d.reports.isEmpty else { return }
        padState = reader.heldSnapshot().state
        send(.reports(d.reports))
    }

    // MARK: Actions out

    private func perform(_ actions: [DevRunCore.Action]) {
        for action in actions {
            switch action {
            case .setCapture(let on):
                if setup?.template.isListening == true {
                    // A listening run reads the raw tap; there is no pad, no frame tap and no volume watch.
                    if on { beginListeningCapture() } else { stopListening() }
                } else if on {
                    device?.frameTap = { [weak self] f, t in MainActor.assumeIsolated { self?.onFrame(f, t) } }
                    device?.profileSlotTap = { [weak self] slot, t in MainActor.assumeIsolated { self?.send(.profileSlot(slot, tNs: t)) } }
                    startVolumeWatch()
                } else {
                    device?.profileSlotTap = nil
                    stopVolumeWatch()
                }
            case .takeSnapshot:
                snapshot = pathControl.snapshot()
                markerWritten = false
            case .writePath(let value):
                writePath(value)
            case .restorePath:
                restorePath()
            case .controllerOps(let step, let ops):
                runControllerOps(step: step, ops: ops)
            case .grantConsent:
                if let l = lease { leaseJob { await l.grantConsent() } }
            case .restoreController:
                restoreController()
            case .setPowerCycleSuspended(let on):
                if let l = lease { leaseJob { await l.suspendPowerCycleRestore(on) } }
            case .writeReport(let report, _):
                write(report)
            case .setHighlights(let h):
                highlights = h
            case .setInstruction(let title, let detail, let total, let elapsed):
                instruction = DevInstruction(title: title, detail: detail, ringTotalNs: total, ringElapsedNs: elapsed, stampedAt: Date())
            case .setLiveStrip(let stats):
                live = stats
            case .needsPrompt(let p):
                prompt = p
            case .clearPrompt:
                prompt = nil
            case .done:
                runEnded()
            }
        }
    }

    // MARK: Volume watch

    /// Only a template with a volume step pays for CoreAudio on the default output device; the receiver's 0x11 reports (the
    /// consumer tap) are read for a volume step and for a template that records the receiver, and the software events (0x03 of
    /// the control interface) for a template that records the receiver. All of it only observes; nothing here sets a volume or a
    /// mute, and nothing is asked of the controller.
    private func startVolumeWatch() {
        guard let t = setup?.template else { return }
        let volume = t.steps.contains { $0.expect?.volume != nil }
        let records = t.recordReceiver == true || t.steps.contains { $0.devKind == .record }
        guard volume || records else { return }
        stopVolumeWatch()
        if volume {
            volumeObserver.start { [weak self] event in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.send(.volumeEvent(event)) } }
            }
            send(.volumeState(volumeObserver.currentState(), tNs: LatencyMeter.nowNs()))
        }
        device?.consumerTap = { [weak self] bytes, t in
            MainActor.assumeIsolated { self?.send(.consumerReport(DevConsumerReport(tNs: t, bytes: bytes))) }
        }
        if records {
            device?.softwareEventTap = { [weak self] bytes, t in
                MainActor.assumeIsolated { self?.send(.softwareEvent(hex: DevRawReport.hex(bytes), tNs: t)) }
            }
        }
        volumeWatching = volume
        tapsOn = true
    }

    private func stopVolumeWatch() {
        guard volumeWatching || tapsOn else { return }
        if volumeWatching { volumeObserver.stop() }
        volumeWatching = false
        tapsOn = false
        device?.consumerTap = nil
        device?.softwareEventTap = nil
    }

    // MARK: Controller ops

    /// Does the step's ops through the lease, one after the other, and sends all their records as one event. An op that had to
    /// be accepted and was not ends the list there (the rest would act on a controller that is not as the template expects).
    private func runControllerOps(step: Int, ops: [DevControllerOpSpec]) {
        let hardware = device?.takeoverForDeveloper?.hardware ?? .bundled       // engine mode: the same bundled description
        let lease = self.lease
        let engine = engineOps
        // Asks of the engine (the test profiles, the keys test) need no lease; the controller's own ops do.
        if lease == nil, !ops.contains(where: \.isEngineOp) {
            let gone = ops.map { DevControllerOpRecord(op: $0.op, status: ControllerOpStatus.leaseEnded, note: "the run does not hold the controller") }
            send(.controllerOpResult(step: step, results: gone, tNs: LatencyMeter.nowNs()))
            return
        }
        let startNs = setup?.t0Ns ?? LatencyMeter.nowNs()
        leaseJob { [weak self] in
            var records: [DevControllerOpRecord] = []
            for spec in ops {
                // The run went on to its restore (the ops deadline, a stop): nothing more goes to the controller.
                if self?.opsCutOff ?? true { break }
                let record: DevControllerOpRecord
                if spec.isKeysProbeOp, let runner = self?.keysProbeRunner {
                    // K1b: the app asks the keys driver itself (no engine, no lease). Armed is remembered, so the run can put it back.
                    // K2d: the same for the keys switch (`keysPath`) and what the engine says of it (`keysPathStatus`).
                    let tMs = Int((LatencyMeter.nowNs() &- startNs) / 1_000_000)
                    if spec.op == "keysPathStatus" { runner.setEngineKeysIfUnset { [weak self] in await self?.engineKeysSource() } }
                    record = await runner.perform(spec, tMs: tMs)
                    if record.status == ControllerOpStatus.ok {
                        if spec.op == "keysProbeArm" { self?.keysProbeArmed = true }
                        else if ["keysProbeDisarm", "keysProbeTerminate"].contains(spec.op) { self?.keysProbeArmed = false }
                    }
                    // The run was stopped while the op was in flight: nobody will ask for the end any more.
                    if self?.isRunning == false {
                        self?.endKeysProbeIfArmed()
                        self?.endKeysPathIfDriver()
                    }
                } else if spec.isEngineOp {
                    let tMs = Int((LatencyMeter.nowNs() &- startNs) / 1_000_000)
                    record = await DevEngineRunner.perform(spec, engine: engine, tMs: tMs)
                    if record.status == ControllerOpStatus.ok {
                        if spec.op == "testSet" {
                            self?.testSetOn = true
                            // The run was stopped while the engine was taking the set: nobody will ask for its end any more.
                            if self?.isRunning == false { self?.endTestSetIfHeld() }
                        } else if spec.op == "testSetEnd" {
                            self?.testSetOn = false
                        } else if spec.op == "padTrial" {
                            self?.padTrialOn = true
                            if self?.isRunning == false { self?.endPadTrialIfHeld() }
                        } else if spec.op == "padTrialEnd" {
                            self?.padTrialOn = false
                        } else if spec.op == "keyMute" {
                            self?.keyMuteDevice = spec.device
                            if self?.isRunning == false { self?.endKeyMuteIfHeld() }
                        } else if spec.op == "keyMuteEnd" {
                            self?.keyMuteDevice = nil
                        }
                    }
                } else if let lease {
                    let built = DevControllerOps.operation(for: spec, hardware: hardware)
                    if let op = built.op {
                        record = DevControllerOpRecord(await lease.perform(op))
                    } else {
                        record = DevControllerOps.invalidRecord(spec, why: built.why ?? "")
                    }
                } else {
                    record = DevControllerOpRecord(op: spec.op, status: ControllerOpStatus.leaseEnded, note: "the run does not hold the controller")
                }
                records.append(record)
                if spec.failed(record) { break }
            }
            self?.send(.controllerOpResult(step: step, results: records, tNs: LatencyMeter.nowNs()))
        }
    }

    /// Where the engine's asks go: the link to the engine in engine mode, else nowhere.
    private var engineOps: DevEngineOps? { driver.mode == .engine ? (device?.developerEngine ?? listedHost?.developerEngine) : nil }

    /// The run asks for the text box (`DevTemplate.typingBox`): the instruction box shows it, with the keyboard focus, while the run is on.
    var typingBoxShown: Bool { isRunning && selectedEntry?.template?.typingBox == true }

    /// The run is over (or the mode is closed): the engine puts the owner's profiles back now if the run held the test set. The set also ends with
    /// the link's connection and, after a crash, at the engine's next start, so this is the prompt end, not the only one.
    private func endTestSetIfHeld() {
        guard testSetOn else { return }
        testSetOn = false
        engineOps?.setTestProfiles(on: false, app: nil) { _, _ in }
    }

    /// The run is over (or the mode is closed): the engine puts the earlier pad back now if the run published a trial pad. It also does so when the
    /// connection ends and, after a crash, an engine restart publishes the stored identity (a trial saves nothing), so this is the prompt end.
    private func endPadTrialIfHeld() {
        guard padTrialOn else { return }
        padTrialOn = false
        engineOps?.padTrial(identity: nil, pattern: .off) { _, _ in }
    }

    /// The run is over (or the mode is closed): the engine puts the keys it switched off back now. It also does so when the connection ends and, after a
    /// crash, at its next start (it clears what is left on the receiver), so this is the prompt end, not the only one.
    private func endKeyMuteIfHeld() {
        guard let device = keyMuteDevice else { return }
        keyMuteDevice = nil
        engineOps?.keyMuteProbe(device: device, controls: []) { _, _ in }
    }

    /// The run is over (or the mode is closed): an armed keys driver is disarmed, so it no longer claims the receiver at the next link. Best effort, and
    /// off the main thread unless the app is quitting (`wait`).
    private func endKeysProbeIfArmed(wait: Bool = false) {
        guard keysProbeArmed else { return }
        keysProbeArmed = false
        keysProbeRunner.disarm(wait: wait)
    }

    /// K2d: the run is over (or the mode is closed): the switch for the Omega's keys goes back to shared, whatever the run set. The renewal of a lease stops too.
    private func endKeysPathIfDriver() {
        keysProbeRunner.putKeysPathBack()
    }

    /// What the engine's status says of the Omega's keys source now (`keysPathStatus`); nil when it says nothing.
    private func engineKeysSource() -> EngineKeysSource? {
        listedHost?.keysStatus?.engineKeysSource
    }

    /// The run is over: give the controller back its own settings, then tell the core what the read-back found.
    private func restoreController() {
        opsCutOff = true
        guard let lease else {
            send(.restoreResult(DevControllerRestoreRecord(ok: false, readBack: "not read back", note: "the run no longer holds the controller")))
            return
        }
        leaseJob { [weak self] in
            let result = await lease.restoreAtRunEnd()
            self?.send(.restoreResult(DevControllerRestoreRecord(result)))
        }
    }

    private func writePath(_ value: String) {
        if let snap = snapshot {
            let marker = DevInflightMarker(pid: getpid(), processStart: ProcessLiveness.startTime(), snapshot: snap,
                                           writtenValue: value, startedAt: DevRunReport.iso(Date()))
            do { try pathControl.writeMarker(marker); markerWritten = true } catch {
                Self.log.error("could not write the run marker: \(error.localizedDescription, privacy: .public)")
            }
        }
        pathControl.write(path: value)
        wroteAnyPath = true
        Self.log.notice("developer run: input path set to \(value, privacy: .public)")
    }

    private func restorePath() {
        if let snap = snapshot {
            // Defaults first, then the marker: a crash in between leaves a marker whose restore is idempotent.
            pathControl.restore(snap)
            restoreNote = wroteAnyPath
                ? "Path put back to \(snap.restoredDescription)"
                : "Driven-by setting left as it was: \(snap.restoredDescription)"
        }
        pathControl.removeMarker()
        snapshot = nil
        markerWritten = false
    }

    private func write(_ report: DevRunReport) {
        var r = report
        r.endedAt = DevRunReport.iso(Date())
        lastReport = r
        let started = DevRunReport.date(fromISO: r.startedAt) ?? Date()
        do {
            lastReportURL = try DevRunReportStore.write(r, startedAt: started, directory: reportDirectory)
        } catch {
            lastReportURL = nil
            self.error = "Could not save the report: \(error.localizedDescription). It is kept in memory until the next run."
            Self.log.error("report write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The sentences of the end-of-run hint, joined with one full stop between them (the stand-down note and the pad reader
    /// hint end in one already, the others do not); nil when there are none.
    nonisolated static func joinedHint(_ parts: [String]) -> String? {
        parts.isEmpty ? nil : parts.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.joined(separator: ". ")
    }

    private func runEnded() {
        endTestSetIfHeld()
        endPadTrialIfHeld()
        endKeyMuteIfHeld()
        endKeysProbeIfArmed()
        endKeysPathIfDriver()
        pumpTask?.cancel()
        generation += 1
        device?.frameTap = nil
        device?.profileSlotTap = nil
        stopVolumeWatch()
        stopListening()
        var parts: [String] = []
        if let t = hint, !t.isEmpty, t.hasPrefix("The pad reader") { parts.append(t) }
        if let note = core.standDownNote { parts.append(note) }
        if let note = restoreNote { parts.append(note) }
        if core.usesController, let r = core.restoreRecord {
            parts.append(r.ok ? "Controller put back (\(r.readBack))"
                              : "The controller could not be confirmed back: \(r.note.isEmpty ? r.readBack : r.note). It is put back when it is next on, or use Controller > Give the controller back its own settings")
        }
        // A run that ends with the controller on another profile than it began on says how to get back (stopped, failed or quit
        // runs included: the owner would not know).
        if let note = core.leftoverProfileNote { parts.append(note) }
        if let url = lastReportURL { parts.append("Report saved: \(url.lastPathComponent)") }
        hint = Self.joinedHint(parts)
        endLease()
        // The last tick may not have run: leave the table and strip in their final state.
        publishDerived()
    }

    // MARK: Published state out

    private func publishDerived() {
        if state != core.state { state = core.state }
        let running = core.isRunning
        if isRunning != running { isRunning = running }
        var paused = false
        if case .paused = core.state { paused = true }
        if isPaused != paused { isPaused = paused }
        if isGo != core.isGo { isGo = core.isGo }
        if prompt != core.prompt { prompt = core.prompt }
        if currentStepIndex != core.currentStepIndex { currentStepIndex = core.currentStepIndex }
        if currentPass != core.pass { currentPass = core.pass }
        let canPrev = core.canGoToPreviousStep
        if canGoToPreviousStep != canPrev { canGoToPreviousStep = canPrev }
        if ask != core.currentAsk { ask = core.currentAsk }
        if usesController != core.rerunBlocked { usesController = core.rerunBlocked }
        if isDialogueStep != core.isDialogueStep { isDialogueStep = core.isDialogueStep }
        if isRestoring != core.isRestoring { isRestoring = core.isRestoring }
        if isListeningRun != core.isListening { isListeningRun = core.isListening }
        let newChips = buildChips()
        if chips != newChips { chips = newChips }
        let results = core.results.map { $0.compactMap { $0 } }
        if passResults != results { passResults = results }
        let newRows = buildRows(results.indices.contains(shownPass) ? results[shownPass] : [])
        if rows != newRows { rows = newRows }
        if !running, case .finished = core.state, live != nil, case .finished = state { /* strip stays at its last values */ }
    }

    private func buildChips() -> [DevPassChips] {
        let steps = core.setupSteps
        guard !steps.isEmpty else { return [] }
        return core.passes.enumerated().map { (p, target) in
            let row = core.results.indices.contains(p) ? core.results[p] : []
            let chips = steps.enumerated().map { (i, s) -> DevChip in
                var status = DevChip.Status.pending
                var caveat = false
                if let v = row.indices.contains(i) ? DevRunCore.latestVerdict(row[i]) : nil {
                    switch v {
                    case .pass:
                        status = .passed
                        caveat = row[i]?.attempts.last(where: { !$0.superseded })?.hiding.map { !$0.conclusive } ?? false
                    case .fail: status = .failed
                    case .skipped: status = .skipped
                    case .inconclusive, .invalid: status = .inconclusive
                    case .recorded:
                        status = .recorded
                        caveat = DevRunCore.noPressRecorded(row[i], kind: s.step.devKind)
                    }
                } else if p == core.pass, core.currentStepIndex == i, core.isRunning {
                    status = .current
                }
                return DevChip(index: i, stepId: s.step.id, title: s.step.title, controls: s.step.controls, status: status, caveat: caveat)
            }
            return DevPassChips(pass: p, target: target, chips: chips, standDown: core.standDownPass == p ? DevSession.standDownChipHelp : nil)
        }
    }

    private func buildRows(_ results: [DevStepResult]) -> [DevResultRow] {
        let steps = core.setupSteps
        return results.map { r in
            let title = steps.indices.contains(r.index) ? steps[r.index].step.title : r.stepId
            let last = r.attempts.last(where: { !$0.superseded }) ?? r.attempts.last
            let m = last?.metrics
            func pct(_ v: Double?) -> String { v.map { String(format: "%.0f %%", $0 * 100) } ?? "–" }
            let verdict = DevRunCore.latestVerdict(r)
            var seen = m?.detail ?? ""
            if seen.isEmpty, let reason = verdict?.reason { seen = reason }
            let (expectedText, background) = Self.expectedCell(steps.indices.contains(r.index) ? steps[r.index] : nil, expected: r.expected)
            let note = Self.resultNote(last, background: background, verdict: verdict)
            return DevResultRow(index: r.index, title: title, expected: expectedText, seen: seen,
                                loss: pct(m?.lossRatio),
                                onset: m?.onsetMs.map { String(format: "%.1f ms", $0) } ?? "–",
                                frames: m.map { $0.framesSeen > 0 ? "\($0.framesSeen)" : "–" } ?? "–",
                                verdict: verdict, attempts: r.attempts.count, note: note,
                                caveat: (verdict == .pass && (last?.hiding.map { !$0.conclusive } ?? false))
                                    || DevRunCore.noPressRecorded(r, kind: steps.indices.contains(r.index) ? steps[r.index].step.devKind : nil))
        }
    }

    /// The Expected cell of a step, and the background items it holds (named, "R3 and L3"; empty for none).
    nonisolated static func expectedCell(_ rs: DevResolvedStep?, expected: DevExpectedItems) -> (text: String, background: String) {
        var text = expected.summary
        var background = ""
        if let rs {
            if let times = rs.step.expect?.times, rs.step.devKind == .digital || rs.step.devKind == .trigger { text = expected.summary(times: times) }
            // A held step watches one item (a trigger has no place in the expected buttons).
            if rs.step.devKind == .held { text = DevJudge.heldSummary(step: rs.step, expected: expected) }
            if rs.step.devKind == .record || rs.step.devKind == .ask || rs.step.devKind == .power || rs.step.devKind == .listen { text = recordExpected }
            if rs.builtInEcho { text = builtInEchoExpected }
            if !rs.background.isEmpty {
                background = rs.background.sorted().map(\.ownerName).joined(separator: " and ")
                text += "; \(background) held in the background"
            }
        }
        return (text, background)
    }

    /// The sentence under a result (its tooltip): a held background item that never dropped, then what the hiding check found.
    nonisolated static func resultNote(_ attempt: DevAttempt?, background: String, verdict: DevVerdict?) -> String? {
        var note = attempt?.hiding?.line
        if !background.isEmpty, verdict == .pass {
            note = "\(background) never dropped: pass." + (note.map { " " + $0.prefix(1).uppercased() + $0.dropFirst() } ?? "")
        }
        return note
    }

    // MARK: Header

    func makeHeader(template: DevTemplate, mapping: ControlMapping) -> DevRunHeader {
        var h = DevRunHeader()
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        h.appBuild = [short, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        if h.appBuild.isEmpty { h.appBuild = "dev" }
        if case .active(let b) = driver.state { h.dextBuild = b }
        switch driver.mode {
        case .engine: h.guiMode = "engine"
        case .inApp: h.guiMode = "inApp"
        case .displayOnly: h.guiMode = "displayOnly"
        }
        if template.isListening {
            // A listening run reads no pad and decodes nothing: these fields stay empty, and `usbDevice` carries what was read.
        } else {
            h.padIdentity = reader.openedIdentityID ?? VirtualPadReader.activeIdentity().id
            h.vpadMaxRateHz = VirtualPadSink.runtimeMaxRateHz()
            h.xlateCore = VirtualPadSink.runtimeXlateCore() == .swift ? "swift" : "c"
        }
        h.mapping = mapping
        h.mappingHash = DevRunReportStore.mappingHash(mapping)
        h.templateId = template.id
        h.templateVersion = template.version
        h.templateSha256 = DevRunReportStore.templateSha256(template)
        h.decodeTable = .current
        if deviceID != DeviceRegistry.envisionID { h.device = deviceID }       // the Envision's reports keep their bytes
        return h
    }
}
