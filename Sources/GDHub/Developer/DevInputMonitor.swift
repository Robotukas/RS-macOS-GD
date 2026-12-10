import Foundation
import Combine

// The shell of the Developer input monitor of one listed controller (docs/plans/omega-plan.md, mockup C): it owns the three listening taps
// (the HID tap, the USB-interface tap for the Xbox-protocol interface, the sound watch), starts them only while somebody looks at the
// monitor, and stops every one of them, closing the Xbox-protocol interface, the moment nobody does. The decoding and naming are
// `DevInputMonitorCore`'s; this file only wires and throttles (the XInput channel is about 490 packets a second; the screen is told about
// ten times a second).
//
// One monitor per listed device (owned by `ListedDevice`), shared by the page's panel and the own window, so an interface is never opened
// twice. The monitor reads when (the page shows it, or its own window is open), the device's Developer mode is off (a Developer run must
// find the interface free), and the receiver is there. An interface has one holder (O7o): while the engine reads the controller's Xbox-protocol
// (game pad) interface (its status says `padWanted`, and its link is up) the monitor does not open that interface at all and shows the pad from the
// engine's input mirror; it opens it itself only when the engine is not reading it. It writes no file and sends nothing to the controller or the receiver; the taps
// only listen.

/// What the drawing reads of the monitor: the controls to light. A separate small object, so the drawing is redrawn only when the lighting
/// changes and not for every refresh of the log.
@MainActor
final class DevInputMonitorLights: ObservableObject {
    @Published private(set) var lit: [String: DevLit] = [:]

    func set(_ new: [String: DevLit]) {
        if new != lit { lit = new }
    }

    /// For a device that has no monitor.
    static let none = DevInputMonitorLights()
}

@MainActor
final class DevInputMonitor: ObservableObject {
    /// How the taps are made: the real ones, or a test's fakes.
    struct Factories {
        var rawTap: @MainActor (DevMatch, Int) -> DevRawTapping
        var usbTap: @MainActor (DevMatch, Int) -> DevUSBInterfaceTapping
        var audio: @MainActor () -> DevAudioWatching
        var nowNs: () -> UInt64
        /// Where recordings go, and the clock they use (tests give a temporary folder; the real one is Documents ▸ GDHub Recordings).
        var recording: InputRecorder.Settings = .real

        static var real: Factories {
            Factories(rawTap: { DevRawTap(match: $0, firstSource: $1) },
                      usbTap: { DevUSBInterfaceTap(match: $0, backend: DevUSBHostBackend(), firstSource: $1) },
                      audio: { DevAudioWatcher(backend: CoreAudioReadOnlyBackend()) },
                      nowNs: { LatencyMeter.nowNs() })
        }
    }

    private(set) var profile: DevInputMonitorProfile
    let deviceName: String
    let lights = DevInputMonitorLights()
    private let factories: Factories

    /// What the panel shows; replaced at most about ten times a second, and only when it differs.
    @Published private(set) var snapshot = DevInputMonitorSnapshot.empty
    /// The taps are open (or being opened) now.
    @Published private(set) var isRunning = false
    /// The monitor is shown in its own window (the page then shows one line instead of the panel).
    @Published private(set) var inOwnWindow = false
    @Published private(set) var isPaused = false

    /// Record in the monitor's header: every line the monitor makes goes to a file from Record to Stop (`InputRecorder`).
    let recorder: InputRecorder
    /// The name of the profile in force on this controller, when something knows it (the app wires it; nil: the file's header leaves it out).
    var profileInForce: (@MainActor () -> String?)?

    private(set) var pageShowing = false
    /// The device's Developer mode is on (the monitor is then stopped, and its panel says so).
    @Published private(set) var developerMode = false
    @Published private(set) var receiverPresent = false

    /// The engine holds the controller's keyboard interface exclusively (docs/plans/omega-plan.md, O7m; its status says so): the monitor's own read of that
    /// interface gets nothing, so its key lines come from the engine's input mirror (`receive(engineInput:)`) with a note that says so.
    @Published private(set) var engineHoldsKeys = false
    /// The engine reads the controller's Xbox-protocol (game pad) interface (docs/plans/omega-plan.md, O7o; `EngineDeviceStatus.padWanted`, with the engine's
    /// link up): the monitor does NOT open that interface (an interface has one holder, and the monitor's open once kept the engine from its pad for twelve
    /// minutes), so its pad lines come from the engine's input mirror, with a note that says so. Not the case (no engine, a stopped one, a link that went
    /// down, a row that leased the interface): the monitor opens it itself, as it did before O7o.
    @Published private(set) var engineReadsPad = false
    /// Told when the monitor starts or stops needing the engine's mirror (`wantsEngineInput`): the page's subscription follows.
    var onEngineInputWantedChange: (() -> Void)?

    private var core: DevInputMonitorCore
    private var rawTap: DevRawTapping?
    private var usbTap: DevUSBInterfaceTapping?
    /// The interfaces the USB tap has attached to the core now (a tap that is stopped while the monitor goes on leaves none of them behind).
    private var usbSources: Set<Int> = []
    private var audio: DevAudioWatching?
    private var timer: Timer?
    private var dirty = false
    private var wall: (ns: UInt64, date: Date) = (0, Date())

    /// The refresh rate of the panel.
    static let flushInterval: TimeInterval = 0.1

    init(profile: DevInputMonitorProfile, deviceName: String, factories: Factories = .real) {
        self.profile = profile
        self.deviceName = deviceName
        self.factories = factories
        self.core = DevInputMonitorCore(profile: profile)
        self.recorder = InputRecorder(controllerName: deviceName, settings: factories.recording)
        recorder.position = { [weak self] in self?.positionWords ?? "" }
        recorder.profileInForce = { [weak self] in self?.profileInForce?() }
        // A recording that ends by itself (60 minutes, 200,000 lines) no longer keeps the taps open. It ends inside a tap's own report, so the
        // taps are closed a moment later, not from within their callback.
        recorder.onEnd = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.reconcile() } }
        }
    }

    /// The words the monitor's header shows after the name: "PC position · 1B1C:3A2A"; what is the case when it shows none.
    var positionWords: String {
        if !snapshot.connection.isEmpty { return snapshot.connection }
        return receiverPresent ? "waiting for the controller's reports" : "not plugged in"
    }

    /// The device's monitor, or nil when its description has no `listen` (the Envision's page has its own).
    convenience init?(description: DeviceDescription, layout: ControlLayout?, learned: LearnedKeys = .empty, factories: Factories = .real) {
        guard let profile = DevInputMonitorProfile(description: description, layout: layout, learned: learned) else { return nil }
        self.init(profile: profile, deviceName: description.displayName, factories: factories)
        self.makeProfile = { [description, layout] keys in DevInputMonitorProfile(description: description, layout: layout, learned: keys) }
    }

    /// Makes the profile again for another set of learned keys (set by the description's initialiser; nil for a monitor made from a profile).
    private var makeProfile: ((LearnedKeys) -> DevInputMonitorProfile?)?

    /// The keys learned for the controller's G-keys changed (O7n): the signal rows follow, for what is read from now on.
    func adoptLearned(_ keys: LearnedKeys) {
        guard let next = makeProfile?(keys), next != profile else { return }
        profile = next
        core.profile = next
    }

    // MARK: When it reads

    /// The taps run while somebody looks, the Developer mode is off and the receiver is there.
    /// A recording keeps it reading even when the panel is hidden.
    var shouldRun: Bool { (pageShowing || inOwnWindow || recorder.isRecording) && !developerMode && receiverPresent }

    /// The page shows the panel (GDHub ▸ Developer ticked, the toggle on, the page on screen, no Developer mode).
    func setPageShowing(_ on: Bool) {
        guard on != pageShowing else { return }
        pageShowing = on
        reconcile()
    }

    func setOwnWindow(_ on: Bool) {
        guard on != inOwnWindow else { return }
        inOwnWindow = on
        reconcile()
    }

    /// The device's Developer mode began or ended. It begins before the run's own taps are made.
    func setDeveloperMode(_ on: Bool) {
        guard on != developerMode else { return }
        developerMode = on
        if on { recorder.stop(.developerMode) }
        reconcile()
    }

    /// The receiver (or the controller on a cable) is plugged in or not.
    func setReceiverPresent(_ on: Bool) {
        guard on != receiverPresent else { return }
        receiverPresent = on
        recorder.note(on ? "Receiver plugged in again. Recording goes on." : "Receiver unplugged. Recording goes on.")
        reconcile()
    }

    /// Everything is closed for good (the app is quitting).
    func shutDown() {
        recorder.stop(.quit)
        pageShowing = false
        inOwnWindow = false
        receiverPresent = false
        reconcile()
    }

    private func reconcile() {
        if shouldRun { startReading() } else { stopReading() }
    }

    // MARK: The engine's keys (O7m)

    /// The monitor reads the engine's mirror now (it is running and the engine holds the keyboard interface, or reads the game pad's: O7o).
    var wantsEngineInput: Bool { isRunning && (engineHoldsKeys || engineReadsPad) }

    /// The engine's status says whether it holds the keyboard interface exclusively (`EngineDeviceStatus.keysExclusive`).
    func setEngineHoldsKeys(_ on: Bool) {
        guard on != engineHoldsKeys else { return }
        let wanted = wantsEngineInput
        engineHoldsKeys = on
        core.setEngineKeys(on)
        dirty = true
        if wanted != wantsEngineInput { onEngineInputWantedChange?() }
    }

    /// The engine reads (true) or does not read (false) this controller's game pad interface (O7o). Going to true while the monitor runs closes its own
    /// USB tap FIRST (that gives the interface back, and the engine's retry takes it), and only then switches to the mirror; going to false while it
    /// runs opens its own tap again. Nothing changes while it is stopped: the next start decides.
    func setEngineReadsPad(_ on: Bool) {
        guard on != engineReadsPad else { return }
        let wanted = wantsEngineInput
        if isRunning, on { stopUSBTap() }
        engineReadsPad = on
        core.setEnginePad(on)
        if isRunning, !on, !profile.usbInterfaces.isEmpty { startUSBTap() }
        dirty = true
        if wanted != wantsEngineInput { onEngineInputWantedChange?() }
    }

    /// The engine's mirror of this controller's input (`EngineEvent.inputChanges`): the keys and the touchpad while the engine holds their interface, the
    /// game pad while the engine reads its interface (O7o).
    func receive(engineInput entries: [EngineInputEntry]) {
        guard isRunning, engineHoldsKeys || engineReadsPad else { return }
        core.engineInput(entries)
        dirty = true
    }

    // MARK: Record

    /// Record can start now (not while Developer mode has the monitor stopped); the button is greyed, not hidden, when not.
    var canRecord: Bool { !developerMode }

    /// Record: the recording starts, and the taps stay open while it runs. Not while Developer mode is on (the monitor is stopped then).
    func startRecording() {
        guard canRecord, recorder.start() else { return }
        reconcile()
    }

    /// Stop: the file is written; the taps close again when nobody else looks.
    func stopRecording() {
        recorder.stop()
        reconcile()
    }

    /// The monitor makes a line (before Pause): it goes to the recording with the time of its report.
    private func recordLine(_ line: DevInputMonitorSnapshot.Line) {
        guard recorder.isRecording else { return }
        let delta = Double(Int64(bitPattern: line.tNs &- wall.ns)) / 1e9
        recorder.record(source: line.source, text: line.text, place: line.place, at: wall.date.addingTimeInterval(delta))
    }

    /// An interface came or went (a controller falling asleep, waking, being unplugged): a line of GDHub's own in the recording.
    private func noteInterface(_ change: DevInterfaceChange, t: UInt64) {
        guard recorder.isRecording else { core.interface(change, tNs: t); return }
        switch change {
        case .attached(let info):
            core.interface(change, tNs: t)
            recorder.note("\"\(core.interfaceTitle(src: info.src) ?? "An interface")\" is back. Recording goes on.")
        case .detached(let src):
            let title = core.interfaceTitle(src: src) ?? "An interface"
            core.interface(change, tNs: t)
            recorder.note("\"\(title)\" went away (the controller fell asleep or was unplugged). Recording goes on.")
        }
    }

    // MARK: Pause and clear

    func togglePause() {
        isPaused.toggle()
        core.setPaused(isPaused)
        if isRunning { flush() } else { snapshot.paused = isPaused }
    }

    func clear() {
        core.clearLog()
        flush()
    }

    // MARK: Time

    /// A kernel time and the date taken together when the taps started: the log's time column is worked out from them.
    var timeBase: (ns: UInt64, date: Date) { wall }

    /// "14:03:21.482" for a kernel time a line carries.
    func timeText(_ tNs: UInt64) -> String { DevInputMonitorText.time(tNs, baseNs: wall.ns, baseDate: wall.date) }

    // MARK: Taps

    private func startReading() {
        guard !isRunning else { return }
        isRunning = true
        core = DevInputMonitorCore(profile: profile)
        core.setPaused(isPaused)
        core.setEngineKeys(engineHoldsKeys)
        core.setEnginePad(engineReadsPad)
        wall = (factories.nowNs(), factories.recording.now())
        core.onLine = { [weak self] line in self?.recordLine(line) }
        let match = profile.match
        let raw = factories.rawTap(match, 0)
        raw.onInterface = { [weak self] change, t in self?.noteInterface(change, t: t); self?.dirty = true }
        raw.onReport = { [weak self] src, id, bytes, t in self?.core.report(src: src, id: id, bytes: bytes, tNs: t); self?.dirty = true }
        rawTap = raw
        if !profile.usbInterfaces.isEmpty, !engineReadsPad { makeUSBTap() }       // O7o: never while the engine reads that interface
        let sound = factories.audio()
        sound.onDevices = { [weak self] blocks, _ in self?.core.audio(devices: blocks); self?.dirty = true }
        sound.onChange = { [weak self] event, t in self?.core.audio(change: event, tNs: t); self?.dirty = true }
        audio = sound
        raw.start()
        usbTap?.start()
        sound.start()
        timer = Timer.scheduledTimer(withTimeInterval: Self.flushInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        flush()
        if engineHoldsKeys || engineReadsPad { onEngineInputWantedChange?() }
    }

    /// The USB-interface tap (the Xbox-protocol interface), made and wired, not yet started.
    private func makeUSBTap() {
        let usb = factories.usbTap(profile.match, DevUSBInterfaceTap.firstSource)
        usb.onInterface = { [weak self] change, t in
            guard let self else { return }
            switch change {
            case .attached(let info): self.usbSources.insert(info.src)
            case .detached(let src): self.usbSources.remove(src)
            }
            self.noteInterface(change, t: t); self.dirty = true
        }
        usb.onReport = { [weak self] src, id, bytes, t in self?.core.report(src: src, id: id, bytes: bytes, tNs: t); self?.dirty = true }
        usb.onNote = { [weak self] text, _ in self?.core.note(text); self?.dirty = true }
        usbTap = usb
    }

    private func startUSBTap() {
        guard usbTap == nil else { return }
        makeUSBTap()
        usbTap?.start()
    }

    /// Closes the USB-interface tap while the monitor goes on (the engine reads the game pad's interface now): the interface is given back before this
    /// returns, and what the tap had attached to the core is taken away with it (no held chip or source of the pad stays behind).
    private func stopUSBTap() {
        guard let usb = usbTap else { return }
        usb.stop()
        usb.onInterface = nil; usb.onReport = nil; usb.onNote = nil
        usbTap = nil
        let t = factories.nowNs()
        for src in usbSources.sorted() { core.interface(.detached(src: src), tNs: t) }
        usbSources = []
    }

    private func stopReading() {
        guard isRunning else { return }
        let wasWantingEngineInput = engineHoldsKeys || engineReadsPad
        isRunning = false
        timer?.invalidate()
        timer = nil
        if let raw = rawTap { raw.stop(); raw.onInterface = nil; raw.onReport = nil }
        if let usb = usbTap { usb.stop(); usb.onInterface = nil; usb.onReport = nil; usb.onNote = nil }
        if let sound = audio { sound.stop(); sound.onDevices = nil; sound.onChange = nil }
        rawTap = nil
        usbTap = nil
        usbSources = []
        audio = nil
        dirty = false
        var empty = DevInputMonitorSnapshot.empty
        empty.paused = isPaused
        snapshot = empty
        lights.set([:])
        if wasWantingEngineInput { onEngineInputWantedChange?() }
    }

    // MARK: Refresh

    private var ticks = 0

    private func tick() {
        ticks += 1
        // The rates and the flashing of the chips change with time, not only with reports: once a second is enough for them.
        if dirty || ticks % 10 == 0 { flush() }
    }

    /// Publishes what the core has now (tests call it instead of waiting for the timer).
    func flush() {
        dirty = false
        guard isRunning else { return }
        let s = core.snapshot(nowNs: factories.nowNs())
        if s != snapshot { snapshot = s }
        lights.set(s.lit)
    }
}
