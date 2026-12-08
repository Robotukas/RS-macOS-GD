import Foundation
import Combine
import os

struct LoggedEvent: Identifiable, Equatable {
    let id = UUID()
    let time: Date
    let text: String
}

@MainActor
final class EnvisionProDevice: ObservableObject, DeviceModule {
    typealias Status = ControllerStatus

    // DeviceModule
    let id = "envision-pro"
    let displayName = "SCUF Envision Pro"
    /// 0x3a08: composite identity while a controller is linked (audio + gamepad + control).
    /// 0x3a09: HID-only identity the receiver takes when no controller is linked.
    let matchList: [(vendorId: Int, productId: Int)] = [(0x1b1c, 0x3a08), (0x1b1c, 0x3a09)]
    static let linkedProductId = 0x3a08
    static let idleProductId = 0x3a09

    static let gamepadUsagePage = 0xFF58
    static let consumerUsagePage = 0x0C
    /// The vendor page of the control channel (interface 4, which also carries the Consumer page). Its input reports other
    /// than the answers to a request (report 0x03) are the controller's software events.
    static let controlUsagePage = 0xFF42
    /// The report ID of a software event on the control channel.
    static let softwareEventReportID: UInt32 = 3
    private let asleepAfter: TimeInterval = 2
    private let maxLogEntries = 500

    /// While editing, every change is written to the user layout file shortly after it happens, so a
    /// crash or relaunch never loses work; Done only locks, Cancel restores the snapshot taken at start.
    @Published var layout: ControlLayout? {
        didSet {
            zoneGeometry = ZoneGeometry.cache(for: layout, reusing: zoneGeometry)
            tooCloseMemo = nil
            if editor.isEditing {
                // Undo: a layout that is about to be replaced is one step unless a burst of edits is already open.
                if !editor.isUndoing, !editor.undoBurstOpen, let old = oldValue, old != layout { editor.recordUndo(old) }
                scheduleLayoutAutosave()
                // Zones: a selection never holds a zone that left the view or a mirror line that is gone.
                pruneZoneSelection()
            }
            refreshRemapConflict()
        }
    }
    /// Every control's zone in image pixels (outline, box, centre, area), by control id: rebuilt when the layout changes,
    /// never per frame, and a control whose zone, x, y, radius and image did not change keeps its geometry. Views and the
    /// overlap rule read this instead of working shapes out again.
    private(set) var zoneGeometry: [String: ZoneGeometry] = [:]
    let editor = LayoutEditor()
    /// The zones that overlap without one holding the other (`ZoneOverlap.tooClose`), worked out when the Zones editor asks
    /// and kept until the layout changes.
    private var tooCloseMemo: [(String, String)]?
    var zoneTooClose: [(String, String)] {
        if let m = tooCloseMemo { return m }
        guard let l = layout else { return [] }
        let found = ZoneOverlap.tooClose(l, geometry: zoneGeometry)
        tooCloseMemo = found
        return found
    }
    private var autosaveWork: DispatchWorkItem?
    /// True once this edit session has written its one backup (the layout as it was before the edit).
    private var editSessionBackedUp = false
    private static let layoutLog = Logger(subsystem: GDHubID.subsystem, category: "layout")

    private func scheduleLayoutAutosave() {
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.autosaveLayoutNow() }
        }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// The autosave while editing. Only the first write of a session keeps a backup (the file as it was before the edit);
    /// the later ones would just fill the 40 slots with the session's own intermediate states.
    func autosaveLayoutNow() {
        editor.closeUndoBurst()
        guard let l = layout else { return }
        if case .written = layoutStore.write(l, backup: !editSessionBackedUp) { editSessionBackedUp = true }
    }

    /// What the screen draws: the controller's report with the button the controller adds for a remapped paddle or SAX key
    /// hidden (`EchoFilter`), so a remapped key lights itself and its pick, not the button it used to send. Equal to the
    /// raw report when nothing is remapped. `rawFrame` is the report as it came.
    @Published private(set) var frame = GamepadFrame()
    /// The latest report exactly as the controller sent it (the input monitor's line).
    var rawFrame: GamepadFrame { latestFrame }
    @Published private(set) var status: Status = .disconnected {
        didSet { if status != oldValue { onStatusChange?(status) } }
    }
    @Published private(set) var eventLog: [LoggedEvent] = []
    /// The mapping the screens show and the Developer mode runs read: the shared learned bindings with the active profile's outputs
    /// (`ProfileComposer.composed()`). An adopted one (a file changed outside this window, another active profile) is already on disk and
    /// saves nothing; an edit splits (`persistEdit`): outputs to the active profile, learned bindings to the mapping file.
    @Published var mapping: ControlMapping {
        didSet {
            guard mapping != oldValue else { return }
            mappingRevision &+= 1
            refreshRemapCaches()
            onMappingChange?(mapping)
            if !adoptingExternalMapping { persistEdit(from: oldValue, to: mapping) }
        }
    }
    /// Called after every mapping change, on the main actor. The app sets it only while this process is the volume-key
    /// writer (in-app mode); it tells `ConsumerKeyMute` the new mapping.
    var onMappingChange: ((ControlMapping) -> Void)?
    /// Bumped on every mapping change; lets the virtual pad feed drop duplicate frames cheaply.
    private(set) var mappingRevision = 0
    /// `mapping.sourcesByOutput()`, recomputed only when the mapping changes (the lighting needs it every frame).
    private(set) var remapSources: [PadOutput: [String]] = ControlMapping.default.sourcesByOutput()
    /// What the driver cannot do for the current mapping yet (`RemapHint.limit`), recomputed only when the mapping changes.
    private(set) var remapLimit: String?
    /// "<Other> was learned with <Paddle>'s signal: re-learn <Other>." for the toolbar, or nil (`RemapHint.conflict`). Worked
    /// out with the layout's labels, so it never shows a raw id; recomputed when the mapping or the layout changes.
    private(set) var remapConflict: String?

    private func refreshRemapCaches() {
        remapSources = mapping.sourcesByOutput()
        remapLimit = RemapHint.limit(of: mapping)
        refreshRemapConflict()
        // The screen's own copy of the rule: new parameters mean a fresh state, and the report on screen is cleaned again
        // with them (the next report may be a while away). The persistent state stays fresh: the pad feed resets on the
        // next report it is given and steps that one first, so this state must step the same one first, not the stale
        // report on screen. The redraw is worked out on a throwaway copy.
        let params = mapping.echoParams
        if params != echoParams {
            echoParams = params
            echoState.reset()
            guard hasFrame else { return }
            var probe = EchoState()
            let word = probe.step(echoParams, frame: latestFrame)
            latestShown = EchoFilter.apply(word, to: latestFrame)
            if frame != latestShown { frame = latestShown }
        }
    }

    private func refreshRemapConflict() {
        let found = RemapHint.conflict(of: mapping) { id in layout?.control(id: id)?.label ?? id }
        if found != remapConflict { remapConflict = found }
    }

    // MARK: Mapping mode (remap plan, "UI (R2)")

    /// Mapping mode is on: a click on a label or a drawn button opens the menu of what it sends.
    @Published private(set) var isRemapping = false
    /// The control whose menu is open (the selection outline on its label and button); nil when no menu is open.
    @Published private(set) var remapMenuControl: String?
    /// The live view was clicked a moment ago: the toolbar hint flashes "Switch Mapping on first".
    @Published private(set) var remapHintFlashing = false
    /// "Re-learn a control…" (Developer menu) is on: a click on a label or a button starts that control's single learn.
    @Published private(set) var isRelearning = false
    /// The control the Re-learn mode last started a learn on (for its bar: "<Label> learned"); nil while it waits for a click.
    @Published private(set) var relearnTarget: String?
    /// A display-only copy of the app (the engine belongs to another copy): it cannot enter Mapping or start a learn.
    /// Set once at launch by the app.
    var displayOnly = false
    private var hintFlashWork: DispatchWorkItem?
    @Published private(set) var learn: LearnSession?
    /// Summary of the last learn step of the most recently finished session.
    @Published private(set) var lastLearnResult = ""

    /// Every parsed report 0x06 with the current mapping, on the main actor (virtual pad feed, design §5.6).
    /// Called after `status` has been set to `.active` for that frame.
    /// `stamp` carries the report's kernel timestamp and callback entry time for the latency meter (zeros when unknown).
    var onFrame: ((GamepadFrame, ControlMapping, LatencyStamp) -> Void)?
    /// Called when `status` changes: asleep, receiver idle and disconnected all mean "pad neutral".
    var onStatusChange: ((Status) -> Void)?
    /// Developer mode: every parsed report 0x06 with its kernel timestamp (ns on `LatencyMeter.nowNs()`), on the main
    /// actor, before the 125 Hz publish cap. Set only while a run is going, so a normal session pays nothing for it.
    var frameTap: ((GamepadFrame, UInt64) -> Void)?
    /// Developer mode, volume checks: every report 0x11 of the receiver's Consumer Control interface (the volume keys:
    /// `11 01` up, `11 02` down, `11 04` mute, `11 00` release) as read, with the time it reached the app (ns on
    /// `LatencyMeter.nowNs()`), on the main actor. It rides on the reader the app already has (`HIDMonitor`, a plain
    /// non-exclusive open, never a seize), so it only observes; the report is still logged as before. Set only while a
    /// run with a volume step, or one that records the receiver, is going.
    var consumerTap: (([UInt8], UInt64) -> Void)?
    /// Developer mode, recordings: every input report 0x03 of the control interface that is not the answer to a request (a key
    /// the app was handed, a status the controller volunteers) as read, with the time it reached the app (ns on
    /// `LatencyMeter.nowNs()`), on the main actor. Only observes; set only while a run that records the receiver is going.
    var softwareEventTap: (([UInt8], UInt64) -> Void)?
    /// The release of the lights description's profile button (the learned binding going from active to inactive between two
    /// reports), on the main actor: the app wires it to `ControllerStatusModel.refreshProfileSoon()`, which asks the control (on its own actor). It costs nothing while it
    /// is nil or the description has no profile button, and only looks at reports that differ from the one before.
    var onProfileButtonReleased: (() -> Void)?
    /// The controller's onboard profile slot as the app last read it (nil = unknown), kept here so Developer mode can say what
    /// it was when a run began. The app wires `ControllerStatusModel.profileSlot` (the main-actor copy of the control's slot) to `noteProfileSlot` (every read, also one that
    /// gave the same value). Not published: the screen reads the slot from the control.
    private(set) var lastProfileSlot: Int?
    /// Developer mode: every slot reading with the time it reached the app (ns on `LatencyMeter.nowNs()`), on the main actor.
    /// Set only while a run is going. It only passes on what the app already read; reading the slot is not asked for by the
    /// run (a run asks the controller for anything only through `takeoverForDeveloper`, after the owner's yes).
    var profileSlotTap: ((Int?, UInt64) -> Void)?
    /// The engine's controller-hold as the app's mirror of the engine status has it (`ControllerStatusModel.hold`; the app wires it to
    /// `noteHold`). Empty (off, setting off) in in-app mode. Developer mode reads it: a template with `requires.hold` is refused in the
    /// picker until the hold is on and held, and a run of a template with `underHold` records it at every step's start and end.
    @Published private(set) var hold = HoldReadout()
    /// Whether macOS lets the engine post keyboard and mouse events (Accessibility), as the app's mirror of the engine status has it
    /// (`ControllerStatusModel.keysAllowed`; the app wires it to `noteKeysAllowed`). false in in-app mode and before the engine says. Developer mode
    /// reads it: a template with `requires.keys` (row 24) is refused in the picker until it is true.
    @Published private(set) var keysAllowed = false
    /// How the engine sends keys and mouse (`ControllerStatusModel.keysPath`; the app wires it to `noteKeysPath`); nil before the engine says and in
    /// in-app mode.
    @Published private(set) var keysPath: KeysPath?
    /// The screens that pick or show a key output need not warn about macOS's permission: keys can be sent now, or they go through the driver's
    /// keyboard and mouse (also while those come up), which need none. Picking a key output then never asks macOS (`PostEventPermission.request()`).
    var keysNeedNoPermission: Bool { keysAllowed || !(keysPath?.needsPermission ?? true) }
    /// Engine mode: what a Developer run asks of the engine besides the controller's channel (the test profiles, the keys test); the app sets it.
    var developerEngine: DevEngineOps?
    /// Developer mode needs the driver manager (input path, engine pid, tap status); the app sets it at launch.
    var driverForDeveloper: DriverManager?
    /// Developer mode asks the controller's own channel only through this guard (one owner, consent, one restore); the app sets
    /// it at launch.
    var takeoverForDeveloper: ControllerTakeover?
    /// Engine mode: Developer mode's lease comes from the engine over the link instead (the app has no takeover there).
    var developerLeaseSource: DevLeaseSource?
    /// Developer mode: non-nil while the mode is on. Exclusive with the layout editor and the guided learn.
    @Published private(set) var dev: DevSession?

    private let store: MappingStore
    /// This device's layout files (docs/plans/omega-plan.md §5): the snapshot, the backups and the layout itself are read and written only
    /// through it, so this device's recovery can never touch another device's.
    private let layoutStore: LayoutStore
    /// The profile library (the one file of every controller, which is the Envision's `envision-pro-profiles.json`).
    private let profilesStore: ProfilesStore
    /// The mapping file as it is: the learned bindings are the shared ones. Its own `outputs` stay as the file has them (the migration's
    /// source); the profiles hold the outputs that count.
    private var sharedMapping: ControlMapping
    /// The whole library as this copy has it: the profiles of every controller. Only `profiles` (this controller's view) is shown and edited;
    /// a save writes the library with this controller's edits merged in, so the profiles of another controller are never lost.
    private var library: ProfilesFile
    /// The Envision's own profiles, out of the library (the screens' chip and Profiles mode read it; edits go through `editProfiles`).
    @Published private(set) var profiles: ProfilesFile
    /// The active profile's id (the engine's status says it; before it does, the engine's state file's, else the default profile).
    private var activeProfileID: String?
    private var mappingWatcher: MappingWatcher?
    private var profilesWatcher: ProfilesWatcher?
    private var adoptingExternalMapping = false
    private static let watcherQueue = DispatchQueue(label: "gdhub.gui.mapping-watch", qos: .utility)
    /// The latest report as it came (the event log, a learn's baseline and the input monitor read this one).
    private var latestFrame = GamepadFrame()
    /// The same report cleaned by `echoState` (what `frame` shows).
    private var latestShown = GamepadFrame()
    private var echoState = EchoState()
    private var echoParams = EchoParams.none
    private var hasFrame = false
    private var lastReportAt: Date?
    private var interfaces: [Int: Int] = [:]
    private var lastRawText: String?
    private var timer: Timer?
    private var learnForward: AnyCancellable?
    private var editorForward: AnyCancellable?

    // Frame publishing is limited to ~125 Hz; events and learning see every frame.
    private var lastPublish = Date.distantPast
    private var flushScheduled = false
    private let publishInterval: TimeInterval = 0.008

    /// The id of the button whose press steps the profile slot, from the lights description.
    private let profileButtonId: String?
    /// The device's lights description (what Developer mode names the profile slots from).
    let lights: LightsDescription

    init(layout: ControlLayout?, store: MappingStore = .envisionPro, lights: LightsDescription = .bundled,
         layoutStore: LayoutStore = .envision) {
        self.lights = lights
        self.profileButtonId = lights.profile?.button
        self.layout = layout
        self.zoneGeometry = ZoneGeometry.cache(for: layout)
        self.store = store
        self.layoutStore = layoutStore
        var startNotes: [String] = []
        let shared = store.loadMovingUnreadableAside { startNotes.append($0) }
        let profilesStore = ProfilesStore(besides: store, files: layoutStore.files)
        // The first launch with profiles copies the mapping file and makes "Default" from its outputs (`ProfilesStore.migrate`).
        let file = profilesStore.loadOrMigrate(mapping: store) { startNotes.append($0) }
        let stateStore = ProfilesStateStore(url: store.url.deletingLastPathComponent().appendingPathComponent(layoutStore.files.profilesState))
        let active = stateStore.load().active
        let own = Self.view(of: file, for: layoutStore.files.deviceID, shared: shared)
        self.profilesStore = profilesStore
        self.sharedMapping = shared
        self.library = file
        self.profiles = own
        self.activeProfileID = active
        self.mapping = ProfileComposer(shared: shared, profiles: own, activeID: active).composed()
        refreshRemapCaches()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.timerTick() } }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        for n in startNotes { log(n) }
        // Views observe the device for the row layout; re-publish only for the editor state that
        // changes it (edit mode and zoom), not for every selection or drag update.
        // The Zones editor also needs the side views to redraw when Labels / Zones is switched and when a zone drag starts
        // or ends (the dragged control's own hotspot is hidden meanwhile).
        editorForward = editor.$isEditing.map { _ in () }
            .merge(with: editor.$zoom.map { _ in () },
                   editor.$editTarget.map { _ in () },
                   editor.$liveZone.map { $0?.id }.removeDuplicates().map { _ in () },
                   editor.$liveZones.map { Set($0.keys) }.removeDuplicates().map { _ in () })
            .dropFirst(5)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    deinit { timer?.invalidate() }

    // MARK: External mapping changes

    /// Watches the mapping file so an edit made outside this window (a script, another copy of the app) is adopted rather
    /// than overwritten by the next save. Called once by the app after init; tests may call it with a temp store.
    func startMappingWatch(debounce: TimeInterval = 0.05) {
        guard mappingWatcher == nil else { return }
        let w = MappingWatcher(store: store, initial: sharedMapping, queue: Self.watcherQueue, debounce: debounce) { [weak self] m in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.adoptExternalMapping(m) } }
        }
        if w.start() { mappingWatcher = w }
        guard profilesWatcher == nil else { return }
        let p = ProfilesWatcher(store: profilesStore, initial: profiles, queue: Self.watcherQueue, debounce: debounce) { [weak self] file in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.adoptExternalProfiles(file) } }
        }
        if p.start() { profilesWatcher = p }
    }

    func stopMappingWatch() {
        mappingWatcher?.stop(); mappingWatcher = nil
        profilesWatcher?.stop(); profilesWatcher = nil
    }

    /// On the main actor. The watcher read the file on its own queue, so by now this app may have saved something newer:
    /// adopt only while the file still holds exactly what was delivered. An adopted mapping is not written back.
    private func adoptExternalMapping(_ m: ControlMapping) {
        guard m != sharedMapping, (try? store.loadStrict()) == m else { return }
        sharedMapping = m
        showComposed()
        log("mapping file changed outside this window; adopted")
    }

    /// This controller's view of the library (`ProfilesFile.view(for:)`); a library with none of its profiles gives its Default, made from the mapping
    /// file as the first launch does.
    private static func view(of file: ProfilesFile, for device: String, shared: ControlMapping) -> ProfilesFile {
        file.view(for: device) ?? ProfilesFile.inMemoryDefault(from: shared, in: file)
    }

    /// The same for the profiles file (another copy, a script, a backup put back).
    private func adoptExternalProfiles(_ file: ProfilesFile) {
        guard file != library, (try? profilesStore.loadStrict()) == file else { return }
        library = file
        profiles = Self.view(of: file, for: layoutStore.files.deviceID, shared: sharedMapping)
        showComposed()
        log("profiles file changed outside this window; adopted")
    }

    /// The engine says another profile is active (its status; the app follows, it never decides). Shown without saving.
    func adoptActiveProfile(id: String?) {
        guard let id, id != activeProfileID else { return }
        activeProfileID = id
        showComposed()
    }

    /// The mapping as the files and the active profile now say it, shown without saving anything.
    private func showComposed() {
        let m = composer.composed()
        guard m != mapping else { return }
        adoptingExternalMapping = true
        mapping = m
        adoptingExternalMapping = false
    }

    private var composer: ProfileComposer { ProfileComposer(shared: sharedMapping, profiles: profiles, activeID: activeProfileID) }

    /// An edit of the composed mapping goes where it belongs: the outputs to the active profile (the profiles file), the learned bindings
    /// to the mapping file. A change in only one of them writes only that file.
    private func persistEdit(from old: ControlMapping, to new: ControlMapping) {
        if new.outputs != old.outputs {
            if profiles.setOutputs(new.outputs, for: composer.resolvedActiveID) { saveLibrary() }
        }
        let learned = ProfileComposer.shared(applying: new, to: sharedMapping)
        if learned != sharedMapping {
            sharedMapping = learned
            store.save(learned)
        }
    }

    // MARK: DeviceModule

    func interfaceConnected(usagePage: Int, productId: Int) {
        interfaces[usagePage, default: 0] += 1
        log("interface connected (page 0x\(String(usagePage, radix: 16, uppercase: true)), product 0x\(String(productId, radix: 16, uppercase: true)))")
        if productId == Self.idleProductId {
            status = .receiverIdle
        } else if status == .disconnected || status == .receiverIdle {
            status = .asleep
        }
    }

    func interfaceDisconnected(usagePage: Int) {
        if let n = interfaces[usagePage] {
            if n <= 1 { interfaces[usagePage] = nil } else { interfaces[usagePage] = n - 1 }
        }
        log("interface removed (page 0x\(String(usagePage, radix: 16, uppercase: true)))")
        if interfaces.isEmpty {
            status = .disconnected
            lastReportAt = nil
        }
    }

    func handle(reportID: UInt32, bytes: [UInt8], usagePage: Int) {
        if reportID == UInt32(DevConsumerReport.reportID), usagePage == Self.consumerUsagePage {
            consumerTap?(bytes, LatencyMeter.nowNs())
        }
        // Interface 4 reports its primary page (Consumer) and carries the control collections (0xFF42); a software event is
        // report 0x03 there. The gamepad interface never matches.
        if reportID == Self.softwareEventReportID, usagePage == Self.consumerUsagePage || usagePage == Self.controlUsagePage {
            softwareEventTap?(bytes, LatencyMeter.nowNs())
        }
        guard usagePage == Self.gamepadUsagePage, reportID == 6 else {
            logRaw(reportID: reportID, bytes: bytes, usagePage: usagePage)
            return
        }
        guard let new = GamepadFrame.parse(bytes) else {
            logRaw(reportID: reportID, bytes: bytes, usagePage: usagePage, prefix: "malformed 0x06")
            return
        }
        ingest(new, stamp: LatencyStamp())
    }

    /// Synchronous entry for the gamepad interface (page 0xFF58), called from the HID callback on the main run loop.
    /// `report` is the IOKit buffer: it is parsed before this returns and never kept. `tK` / `tC`: see `HIDMonitor`.
    func handleGamepadReport(reportID: UInt32, report: UnsafeBufferPointer<UInt8>, tK: UInt64, tC: UInt64) {
        guard reportID == 6 else {
            handle(reportID: reportID, bytes: Array(report), usagePage: Self.gamepadUsagePage)
            return
        }
        guard let new = GamepadFrame.parse(report) else {
            handle(reportID: reportID, bytes: Array(report), usagePage: Self.gamepadUsagePage)      // logs it as malformed
            return
        }
        ingest(new, stamp: LatencyStamp(tK: tK, tC: tC, tD: 0))
    }

    private func ingest(_ new: GamepadFrame, stamp: LatencyStamp) {
        let now = Date()
        lastReportAt = now
        if status != .active { status = .active }

        let previous = hasFrame ? latestFrame : GamepadFrame()
        for e in new.diff(from: previous) { log(e.text, at: now) }
        latestFrame = new
        hasFrame = true
        if let hook = onProfileButtonReleased, let id = profileButtonId, new != previous,
           mapping.wasReleased(id, from: previous, to: new) { hook() }
        // The screen steps its own copy of the rule on every report (not at the publish rate); the pad feed, the developer
        // tap and a learn keep reading the raw report.
        latestShown = EchoFilter.apply(echoState.step(echoParams, frame: new), to: new)
        onFrame?(new, mapping, stamp)
        frameTap?(new, stamp.tK != 0 ? stamp.tK : LatencyMeter.nowNs())
        publish(latestShown)
        learn?.feed(new, now: now)
    }

    // MARK: Modes

    /// The one place that says which mode may start and what a click does, built from the device's state.
    var modeGate: ModeGate {
        ModeGate(isEditing: editor.isEditing, devOn: dev != nil, remapping: isRemapping,
                 learning: learn.map { $0.mode == .guided ? .guided : .single } ?? .none,
                 displayOnly: displayOnly, relearning: isRelearning, profiling: isEditingProfiles)
    }

    /// Profiles mode (the chip's "Edit profiles…") is on: the picture gives way to the folders and the profiles.
    @Published private(set) var isEditingProfiles = false

    /// Switches Profiles mode on (it switches Mapping off first). Refused while Edit layout, Developer mode, Re-learn or a learn is on, and in a
    /// display-only copy.
    @discardableResult
    func beginProfiles() -> Bool {
        guard modeGate.canBeginProfiles else { return false }
        endRemapping()
        isEditingProfiles = true
        return true
    }

    func endProfiles() {
        if isEditingProfiles { isEditingProfiles = false }
    }

    /// Changes the profiles file: `change` edits a copy and says whether it did anything; a changed copy is saved (`ProfilesStore.save` keeps the
    /// backup), kept, and the mapping shown follows the active profile. A switch of profile never comes here (the engine keeps that in its state
    /// file). A display-only copy changes nothing.
    @discardableResult
    func editProfiles(_ change: (inout ProfilesFile) -> Bool) -> Bool {
        guard !displayOnly else { return false }
        var f = profiles
        guard change(&f), f != profiles else { return false }
        profiles = f
        saveLibrary()
        showComposed()
        return true
    }

    /// Writes the library with this controller's view merged into it (the profiles of every other controller stay as they were). With none of
    /// another controller's in the file this is exactly `profiles`, as it always was.
    private func saveLibrary() {
        library = library.replacingView(of: layoutStore.files.deviceID, with: profiles)
        profilesStore.save(library)
    }

    /// Switches "Re-learn a control…" on (it switches Mapping off first). Refused while Developer mode or Edit layout is on, while a
    /// learn runs and in a display-only copy.
    @discardableResult
    func beginRelearn() -> Bool {
        guard modeGate.canBeginRelearn else { return false }
        endRemapping()
        relearnTarget = nil
        isRelearning = true
        return true
    }

    /// Switches Re-learn off; a learn it started and that is still running is cancelled.
    func endRelearn() {
        guard isRelearning else { return }
        if learn?.mode == .single { cancelLearn() }
        isRelearning = false
        relearnTarget = nil
    }

    /// GDHub ▸ Developer was unticked: Developer mode, Edit layout, Re-learn and a guided Learn all end (Edit layout keeps what it
    /// autosaved, as Done does). Mapping and the live view stay.
    func endDeveloperTools() {
        if let session = dev {
            if session.isRunning { session.stop() }
            endDeveloper()
        }
        if editor.isEditing { lockLayout() }
        if isRelearning { endRelearn() }
        if learn?.mode == .guided { cancelLearn() }
    }

    /// Switches Mapping mode on. Refused while the layout is being edited, while Developer mode is on and in a display-only
    /// copy. A running learn keeps going.
    @discardableResult
    func beginRemapping() -> Bool {
        guard modeGate.canBeginRemapping, !isRemapping else { return false }
        isRemapping = true
        hintFlashWork?.cancel()
        remapHintFlashing = false
        return true
    }

    /// Switches Mapping mode off and closes the menu state. A running learn keeps going.
    func endRemapping() {
        guard isRemapping else { return }
        isRemapping = false
        remapMenuControl = nil
    }

    /// The menu presenter marks the control whose menu is open (and clears it when the menu closes).
    func setRemapMenuControl(_ id: String?) {
        if remapMenuControl != id { remapMenuControl = id }
    }

    /// A click in the live view: flash the hint for a moment (decision C: no learn, no menu).
    func flashRemapHint() {
        hintFlashWork?.cancel()
        remapHintFlashing = true
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.remapHintFlashing = false }
        }
        hintFlashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    /// What a click (or an accessibility press) on a drawn button or a label does, decided in one place by `ModeGate`:
    /// Edit layout selects a label, Mapping calls `openMenu`, the live view flashes the hint. It never starts a learn
    /// (decision C): learning is "Learn all (guided)" or "Re-learn…" in the menu. Returns what it did.
    @discardableResult
    func handleClick(on target: ModeGate.ClickTarget, controlID: String, extendSelection: Bool = false,
                     openMenu: () -> Void) -> ModeGate.ClickAction {
        let action = modeGate.clickAction(on: target)
        switch action {
        case .selectLabel: editor.toggleSelection(controlID, extend: extendSelection)
        case .openMenu: openMenu()
        case .flashHint: flashRemapHint()
        case .startLearn:
            relearnTarget = controlID
            startLearn(controlId: controlID)
        case .none: break
        }
        return action
    }

    /// Makes `id` send `output`. The mapping's `didSet` saves it and the engine picks it up. A display-only copy changes nothing.
    func setOutput(_ output: ControlOutput, for id: String) {
        guard !displayOnly else { return }
        var m = mapping
        m.setOutput(output, for: id)
        mapping = m
    }

    /// Back to what `id` sends if never touched.
    func resetOutput(for id: String) {
        guard !displayOnly, mapping.isRemapped(id) else { return }
        var m = mapping
        m.outputs[id] = nil
        mapping = m
    }

    /// Clears every remap (never learned buttons).
    func resetAllRemaps() {
        guard !displayOnly, !mapping.outputs.isEmpty else { return }
        var m = mapping
        m.resetAllOutputs()
        mapping = m
    }

    // MARK: Learning

    func startGuidedLearn() {
        guard let layout else { return }
        beginLearn(controls: layout.controlsByOrder, mode: .guided)
    }

    func startLearn(controlId: String) {
        guard let c = layout?.control(id: controlId) else { return }
        beginLearn(controls: [c], mode: .single)
    }

    func skipLearn() { learn?.skip() }

    // MARK: Layout editing

    /// Changes one control and writes the layout once. When what the change touched is something zones are made from (its
    /// zone, x / y / radius / shape, picture, placement or link) the followers of that control are brought up to date in the
    /// same write (`ControlLayout.applyingFollows`, with the control as the one explicit change); a label edit costs nothing
    /// extra. This and `editLayout` are the only callers of the propagation: `didSet`, undo, Cancel, restore, reset and
    /// recovery put back a layout that is already consistent and never propagate.
    func updateControl(_ id: String, _ change: (inout ControlLayout.Control) -> Void) {
        // The id may name a button or a light (a zone item).
        guard let old = layout, let before = old.zoneItem(id: id) else { return }
        var l = old
        l.updateZoneItem(id, change)
        if let after = l.zoneItem(id: id), after.followInputsDiffer(from: before) { l = l.applyingFollows(old: old, explicit: [id]) }
        layout = l
    }

    /// An action on several controls (Align, Follow / Unlink, Follow the first selected, mirror lines): `body` changes a copy
    /// of the layout and returns the ids it changed itself (the explicit ones, which are not re-placed); the followers are
    /// propagated once on that copy and `layout` is assigned once, so the action is one undo step and one autosave. Nothing is
    /// assigned when the result equals the layout. Returns whether the layout changed. Callers that are discrete editing
    /// actions wrap this in `discreteEdit` so a still-open burst of an earlier edit cannot swallow them.
    @discardableResult
    func editLayout(_ body: (inout ControlLayout) -> Set<String>) -> Bool {
        guard let old = layout else { return false }
        var l = old
        let explicit = body(&l)
        let result = l.applyingFollows(old: old, explicit: explicit)
        guard result != old else { return false }
        layout = result
        return true
    }

    /// The highest mirror line number given out per picture in this run, so a removed line's id is not given out again
    /// (`ControlLayout.addMirrorLine(minimumNumber:)`).
    var mirrorLineHighWater: [String: Int] = [:]

    /// Apply a leader preset ("oneCorner", "twoCorners" or nil for straight) to controls, discarding hand-placed corners.
    func setLeaderPreset(_ preset: String?, for ids: Set<String>) {
        for id in ids { updateControl(id) { $0.leaderPreset = preset; $0.leader = nil } }
    }

    private var layoutBeforeEdit: ControlLayout?

    func beginEditingLayout() {
        guard modeGate.canBeginEditing else { return }
        layoutBeforeEdit = layout
        if let layout { layoutStore.writePreEditSnapshot(layout) }
        editSessionBackedUp = false
        editor.endEditSession()
        editor.isEditing = true
    }

    /// If the app was quit (or relaunched) while editing, autosave has already written the
    /// in-progress state. Offer the layout from before that session instead and keep the autosaved
    /// one as a backup. Called once at startup.
    func recoverInterruptedEditIfNeeded() {
        guard let snapshot = layoutStore.recoverInterruptedEdit(current: layout) else { return }      // this device's own snapshot only
        layout = snapshot
        editor.endEditSession()
        log("recovered the layout from before an interrupted edit session (the in-progress one is in layout-backups)")
    }

    func restoreLayout(from url: URL) {
        guard let l = layoutStore.load(from: url) else { return }
        editor.isEditing = false
        editor.selection = []
        editor.endEditSession()
        layout = l
        layoutStore.save(l)
        log("layout restored from \(url.lastPathComponent)")
    }

    /// Leave edit mode and throw away everything changed since it was entered.
    func cancelEditingLayout() {
        editor.isEditing = false
        autosaveWork?.cancel()
        if let l = layoutBeforeEdit { layout = l; layoutStore.save(l) }
        layoutStore.clearPreEditSnapshot()
        editor.selection = []
        editor.zoom = 1
        editor.endEditSession()
        log("layout edits discarded")
    }

    /// Where leaders leave the selected labels: "side", "below", "above" or nil for automatic.
    func setLeaderAttach(_ attach: String?, for ids: Set<String>) {
        for id in ids { updateControl(id) { $0.leaderAttach = attach } }
    }

    func setLeaderOrientation(_ orientation: String?, for ids: Set<String>) {
        for id in ids { updateControl(id) { $0.leaderOrientation = orientation } }
    }

    /// Swap horizontal-first / vertical-first for each control (relative to what it currently shows).
    func flipLeaderOrientation(for ids: Set<String>) {
        for id in ids {
            updateControl(id) {
                let current = $0.leaderOrientation ?? "auto"
                $0.leaderOrientation = current == "vFirst" ? "hFirst" : (current == "hFirst" ? "vFirst" : "flip")
            }
        }
    }

    func selectAllLabels() {
        editor.selection = Set((layout?.controls ?? []).map(\.id))
    }

    func moveView(_ side: ControlLayout.Side, dx: Int, dy: Int) {
        guard var l = layout else { return }
        l.moveView(side, dx: dx, dy: dy)
        layout = l
    }

    /// "Make even" under a view: both label spaces the same (`LabelSpace.even`), never less than the labels `need`. One undo
    /// step of its own. Nothing happens when the space is already that.
    func evenLabelSpace(_ side: ControlLayout.Side, need: Double) {
        guard var l = layout else { return }
        let now = l.gutters(for: side)
        let even = LabelSpace.even(now, need: need)
        guard even != now else { return }
        editor.closeUndoBurst()
        l.setGutters(even, for: side)
        layout = l
        editor.closeUndoBurst()
    }

    func setViewColumns(_ cols: [[ControlLayout.Side]]) {
        guard var l = layout else { return }
        l.viewColumns = cols.map { $0.map(\.rawValue) }
        layout = l
    }

    /// Lock the layout: leave edit mode and persist it.
    func lockLayout() {
        editor.isEditing = false
        autosaveWork?.cancel()
        editor.selection = []
        editor.zoom = 1
        editor.endEditSession()
        // Done keeps one more backup (the state the last autosave wrote). The before-edit snapshot is deleted only once
        // the file really holds the layout; otherwise it stays, so the next start can offer the layout from before.
        if let l = layout, !layoutStore.save(l, backup: true) {
            Self.layoutLog.error("Layout could not be saved; the before-edit snapshot is kept")
            log("Layout could not be saved")
            return
        }
        layoutStore.clearPreEditSnapshot()
        log("layout saved")
    }

    /// Sets (or, with nil, resets) a control's zone through `Zone.sanitized`: a zone with a number that is not finite
    /// keeps the previous one, sizes never reach zero. Returns false when the control is unknown.
    @discardableResult
    func setZone(_ zone: Zone?, for id: String) -> Bool {
        guard layout?.zoneItem(id: id) != nil else { return false }
        updateControl(id) { $0.zone = zone?.sanitized(previous: $0.zone) }
        return true
    }

    func resetLayout() {
        editor.closeUndoBurst()          // while editing the reset is a step of its own (Undo puts the layout back)
        layoutStore.deleteUserLayout()
        layout = layoutStore.loadFromBundle()
        editor.selection = []
        editor.switchTarget(editor.editTarget)      // drops a selected point, an outline being redrawn and a drag
        log("layout reset to built-in")
    }
    func backLearn() { learn?.back() }

    func cancelLearn() { learn?.cancel() }

    // MARK: Developer mode

    /// Switches Developer mode on. Cancels a learn in progress; refuses while the layout is being edited, while Mapping is on,
    /// while it is already on, or when there is no driver manager to run against.
    @discardableResult
    func beginDeveloper() -> Bool {
        guard modeGate.canBeginDeveloper, let driver = driverForDeveloper else { return false }
        cancelLearn()
        dev = DevSession(device: self, driver: driver)
        return true
    }

    /// A reading of the profile slot (or nil when it was cleared): remembered, and passed to a run that is going.
    func noteProfileSlot(_ slot: Int?, tNs: UInt64 = LatencyMeter.nowNs()) {
        lastProfileSlot = slot
        profileSlotTap?(slot, tNs)
    }

    /// A new reading of the engine's hold status (from the status mirror), on the main actor.
    func noteHold(_ readout: HoldReadout) {
        if hold != readout { hold = readout }
    }

    /// A new reading of whether the engine may post keys and mouse events (from the status mirror), on the main actor.
    func noteKeysAllowed(_ allowed: Bool) {
        if keysAllowed != allowed { keysAllowed = allowed }
    }

    /// A new reading of how the engine sends keys and mouse (from the status mirror), on the main actor.
    func noteKeysPath(_ path: KeysPath?) {
        if keysPath != path { keysPath = path }
    }

    /// Engine mode: the status the engine reports keeps `lastProfileSlot` true; a Developer run is told each reading, with the engine's
    /// own time, by `EngineEvent.profileSlot` (`noteProfileSlot(_:tNs:)`), so this does not pass it on.
    func rememberProfileSlot(_ slot: Int?) {
        lastProfileSlot = slot
    }

    /// Switches Developer mode off: stops a run (which writes its report and restores the input path), closes the pad
    /// reader and drops the session.
    func endDeveloper() {
        guard let session = dev else { return }
        session.shutDown()
        dev = nil
    }

    private func beginLearn(controls: [ControlLayout.Control], mode: LearnSession.Mode) {
        guard modeGate.canLearn else { return }
        learn?.cancel()
        let session = LearnSession(
            controls: controls, mode: mode, baseline: latestFrame,
            refusal: { [weak self] a in
                guard let self else { return nil }
                return LearnGuard.refusal(mapping: self.mapping, assignment: a) { id in
                    self.layout?.control(id: id)?.label ?? id.uppercased()
                }
            },
            onAssign: { [weak self] a in self?.mapping.apply(a) },
            onFinish: { [weak self] in
                // Defer so the session can finish updating itself first; keep the final
                // result visible for a moment.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.learnFinished() } }
            })
        learn = session
        learnForward = session.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.objectWillChange.send() } }
        }
    }

    private func learnFinished() {
        // Only clear if the finished session is still the current one.
        if let l = learn, l.isFinished {
            lastLearnResult = l.lastResult
            learn = nil
            learnForward = nil
        }
    }

    // MARK: Log

    func clearLog() { eventLog.removeAll() }

    private func log(_ text: String, at time: Date = Date()) {
        eventLog.insert(LoggedEvent(time: time, text: text), at: 0)
        if eventLog.count > maxLogEntries { eventLog.removeLast(eventLog.count - maxLogEntries) }
    }

    private func logRaw(reportID: UInt32, bytes: [UInt8], usagePage: Int, prefix: String? = nil) {
        let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        let source: String
        if let prefix { source = prefix }
        else if usagePage == Self.consumerUsagePage { source = "consumer interface" }
        else { source = "page 0x\(String(usagePage, radix: 16, uppercase: true))" }
        let text = "\(source) id=0x\(String(format: "%02x", reportID)) [\(bytes.count)]: \(hex)"
        if text == lastRawText { return } // collapse identical consecutive reports
        lastRawText = text
        log(text)
    }

    // MARK: Publishing / sleep detection

    private func publish(_ f: GamepadFrame) {
        let now = Date()
        if now.timeIntervalSince(lastPublish) >= publishInterval {
            lastPublish = now
            if frame != f { frame = f }
        } else if !flushScheduled {
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + publishInterval) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.flushScheduled = false
                    self.lastPublish = Date()
                    if self.frame != self.latestShown { self.frame = self.latestShown }
                }
            }
        }
    }

    private func timerTick() {
        if status == .active, let last = lastReportAt, Date().timeIntervalSince(last) > asleepAfter {
            status = .asleep
            // Make sure the UI shows the last frame.
            if frame != latestShown { frame = latestShown }
        }
        learn?.tick()
    }
}
