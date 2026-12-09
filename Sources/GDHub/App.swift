import SwiftUI
import AppKit
import IOKit.hid
import Combine
import os

/// Owns the HID monitor and device modules and routes reports to them.
@MainActor
final class AppModel: ObservableObject {
    let envision: EnvisionProDevice
    /// The other registered devices: listed in the sidebar, watched in the I/O Registry only (nothing is opened). The Envision
    /// is not here, it has its own object above.
    let listed: [ListedDevice]
    private var usbWatcher: USBPresenceWatcher?
    let modules: [DeviceModule]
    let monitor: HIDMonitor
    /// Driver install state, dext connection and the virtual pad sink (design §5.6). In engine and display-only mode it
    /// never touches the dext: the headless engine (engine-agent-plan) owns the pad.
    let driver: DriverManager
    let guiMode: GUIMode
    /// What the screens read of the controller. In engine mode the engine holds the control channel and this is fed from its status
    /// (link events and the status file); a display-only copy reads the file; only in in-app mode (and after the E1 fall-back to it)
    /// is it fed from a local control, built at run time (`startLocalController`).
    let controllerStatus: ControllerStatusModel
    /// In-app mode only: this process owns the controller's control channel and the guard for everything that changes it. nil in
    /// engine and display-only mode: the engine is the only sender, so this app builds no `EnvisionProControl`, no
    /// `ControllerTakeover` and no sender.
    private var localController: LocalController?
    /// Whether the Mac's output is muted (own CoreAudio observer; the Developer session has its own).
    let hostAudio = HostAudioState()
    /// C2: the app's end of the link to the engine (engine mode only). C3: it carries the controller status events and the commands.
    private var engineLink: EngineLink?
    /// C3: keeps `controllerStatus` true from the engine's reports (engine and display-only mode).
    private var controllerFeed: EngineControllerFeed?
    private var controllerFileWatcher: EngineControllerStatusWatcher?
    private var controllerFeedTask: Task<Void, Never>?
    private var engineRemote: EngineControllerRemote?
    /// C3b: Developer mode's controller lease, held by the engine for this link (engine mode only).
    private var engineLeases: EngineLeaseSource?
    private var controlStatusSub: AnyCancellable?
    private var profileSlotSub: AnyCancellable?
    private var holdSub: AnyCancellable?
    private var keysSub: AnyCancellable?
    private var keysPathSub: AnyCancellable?
    private var profileSub: AnyCancellable?
    private var editingSub: AnyCancellable?
    /// What each listed controller's Mapping mode follows of the engine's keys status (Accessibility).
    private var listedKeysSub: AnyCancellable?
    /// The on-screen strips of the TrackPad Shifters (O7f), one for each controller that has them.
    private var zoneStrips: [ZoneStripController] = []
    /// The volume-key writer of in-app mode (also after a fall-back to in-app). nil while the engine, or another copy, is the owner.
    private var volumeKeys: ConsumerKeyMute?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var routes: [ObjectIdentifier: (module: DeviceModule, usagePage: Int)] = [:]

    init() {
        // Decided once, before DriverManager exists: engine (agent installed, /Applications copy), display-only
        // (agent installed, any other copy) or in-app (no agent: today's code path).
        let mode = EngineAgent.guiMode(bundlePath: Bundle.main.bundlePath, installed: EngineAgent().isInstalled)
        guiMode = mode
        driver = DriverManager(mode: mode)
        let layout = ControlLayout.load()
        envision = EnvisionProDevice(layout: layout)
        envision.displayOnly = mode == .displayOnly       // another copy owns the engine: no Mapping, no learn here
        envision.startMappingWatch()
        listed = DeviceRegistry.listed.map { ListedDevice(description: $0) }
        // A listed controller that can be mapped follows its own profiles in the library (a copy that does not own the engine changes nothing).
        for device in listed {
            device.mapping?.displayOnly = mode == .displayOnly
            device.mapping?.startWatching()
        }
        modules = [envision]
        monitor = HIDMonitor(matchList: modules.flatMap { $0.matchList })
        // In-app mode builds the local control below; in engine mode the model asks the engine over the link, in display-only mode
        // it only reads.
        if mode == .engine {
            let requirement = PeerRequirement.forSelf()     // the app's own signature, once
            let link = EngineLink(makeTransport: { XPCEngineTransport(requirement: requirement) })
            engineLink = link
            let leases = EngineLeaseSource(link: link)
            engineLeases = leases
            envision.developerLeaseSource = leases
            let interfaceLease = EngineInterfaceLease(link: link)
            let remote = EngineControllerRemote(link: link)
            engineRemote = remote
            // The input mirror: a listed controller's page asks the engine for its input while it is shown (a game pad only the engine can read).
            let inputMirror = EngineInputMirrorClient(link: link)
            listed.forEach { $0.developerInterfaceLease = interfaceLease; $0.developerEngine = remote; $0.inputMirror = inputMirror }
            envision.developerEngine = remote
            // The profile chip of a listed controller asks the engine to switch that controller's own profile.
            for device in listed { device.mapping?.selectsProfile = { id, profile in remote.selectProfile(id: profile, device: id) } }
            // O7h: the strip of a held TrackPad Shifter (the zones, on the Mac's screen) is the helper's (`GDHub --strip`, its own LaunchAgent), from the
            // engine's zones-only feed, with this window closed and with this app quit: there is never a second one here.
            listed.forEach { $0.appShowsStrip = false }
        }
        // In-app mode (no agent) keeps the strip in the app, as before.
        zoneStrips = Self.makeZoneStrips(mode: mode, listed: listed, presenter: { ZoneStripPanel() })
        controllerStatus = ControllerStatusModel(lights: .bundled, remote: engineRemote)
        // The engine is the only sender in engine and display-only mode: its Bragi replies are none of this copy's business.
        monitor.dropsControlReplies = mode != .inApp

        monitor.onDeviceMatched = { [weak self] device, page in
            guard let self, let info = self.monitor.info(for: device),
                  let module = self.modules.first(where: { $0.matches(vendorId: info.vendorId, productId: info.productId) })
            else { return }
            self.routes[ObjectIdentifier(device)] = (module, page)
            module.interfaceConnected(usagePage: page, productId: info.productId)
        }
        monitor.onDeviceRemoved = { [weak self] device in
            guard let self, let route = self.routes.removeValue(forKey: ObjectIdentifier(device)) else { return }
            route.module.interfaceDisconnected(usagePage: route.usagePage)
        }
        // The linked controller's control interface first: the idle receiver identity has the control page too, and nothing that
        // changes the controller may go there (the control checks `channelLinked` before every frame of the takeover).
        monitor.onDevicesChanged = { [weak self] in self?.refreshControlLink() }
        // The gamepad interface (0xFF58, ~1 kHz) is handled synchronously in the HID callback; the Bragi control
        // interface keeps the copying path because its handler can send output reports.
        monitor.synchronousUsagePages = [EnvisionProDevice.gamepadUsagePage]
        monitor.onSynchronousInputReport = { [weak self] _, reportID, report, tK, tC in
            self?.envision.handleGamepadReport(reportID: reportID, report: report, tK: tK, tC: tC)
        }
        monitor.onInputReport = { [weak self] device, reportID, bytes in
            guard let self, let route = self.routes[ObjectIdentifier(device)] else { return }
            route.module.handle(reportID: reportID, bytes: bytes, usagePage: route.usagePage)
        }
        // Every slot reading (also a repeat of the same value) goes to the device, which hands it to a Developer run. In engine mode
        // the engine reads the slot (it sees Profile in report 0x06 itself); in-app mode asks its own control (`startLocalController`).
        // In engine mode the engine's own readings reach a run as `EngineEvent.profileSlot` with their time; this only keeps the last one.
        let status = controllerStatus
        profileSlotSub = status.$profileSlot.sink { [weak self, weak envision] slot in
            if self?.localController != nil { envision?.noteProfileSlot(slot) } else { envision?.rememberProfileSlot(slot) }
        }
        // The engine's hold status, for Developer mode (row 21: the picker's requirement and the step records).
        holdSub = status.$hold.sink { [weak envision] hold in envision?.noteHold(hold) }
        // Whether macOS lets the engine type and click (row 24's requirement).
        keysSub = status.$keysAllowed.sink { [weak envision] allowed in envision?.noteKeysAllowed(allowed) }
        keysPathSub = status.$keysPath.sink { [weak envision] path in envision?.noteKeysPath(path) }
        // The engine's active profile: the screens show its outputs (nothing is saved for a switch).
        profileSub = status.$profile.sink { [weak envision] profile in envision?.adoptActiveProfile(id: profile?.id) }
        // Whether macOS lets the engine type and click, for the Mapping menus of the listed controllers (their key picks warn about it too).
        let listedMappings = listed.compactMap(\.mapping)
        listedKeysSub = status.$keysAllowed.combineLatest(status.$keysPath).sink { allowed, path in
            listedMappings.forEach { $0.noteKeys(allowed: allowed, path: path) }
        }
        hostAudio.start()
        // In-app mode: this process holds the control channel and the guard (today's C1 wiring), built here at run time. The Cmd-Q
        // gate and the Mac's sleep and wake observers belong to it; in engine mode the engine has them.
        if mode == .inApp { startLocalController() }
        monitor.start()
        startUSBWatch()
        envision.recoverInterruptedEditIfNeeded()
        envision.driverForDeveloper = driver
        listed.forEach { $0.driverForDeveloper = driver }
        // A Developer run that never finished (crash, kill) left the input path switched: put it back.
        if let note = DevInputPathControl().restoreOnLaunchIfNeeded(mode: mode) {
            Logger(subsystem: "com.interlinked.gdhub", category: "devmode").notice("\(note, privacy: .public)")
        }
        // Cmd-Q in the middle of a run: write the report and put the input path back before the process ends, in every
        // mode (the in-app observer below only deals with the pad).
        let devTerminate = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.envision.dev?.finishForTermination()
                // A listening run on a listed controller's page: the report is written and the tap is closed too.
                self?.listed.forEach { $0.dev?.finishForTermination() }
                // The input monitors: every tap closed, the Xbox-protocol interface given back.
                self?.listed.forEach { $0.inputMonitor?.shutDown() }
            }
        }
        lifecycleObservers.append(devTerminate)
        if mode == .inApp { wireVirtualPad() }
        // The engine could not start: this session owns the pad itself (E1 fallback).
        driver.onFallbackToInApp = { [weak self] in
            self?.engineLink?.stop()                        // no engine to talk to any more
            self?.stopEngineControllerFeed()                // and none to listen to: this process holds the controller now
            self?.monitor.dropsControlReplies = false
            self?.startLocalController()
            self?.wireVirtualPad()
        }
        // The engine's controller status: engine mode (link events, the read at connect, the file) and display-only (the file only).
        if mode != .inApp { startEngineControllerFeed() }
        // The link to the engine: engine mode only (not in-app, where there is no engine, and not display-only, which never talks to it).
        if mode == .engine, let link = engineLink {
            let feed = controllerFeed
            let remote = engineRemote
            let leases = engineLeases
            let envision = envision
            let model = controllerStatus
            let listedDevices = listed
            remote?.onFailure = { text in DispatchQueue.main.async { MainActor.assumeIsolated { model.noteCommandFailure(text) } } }
            link.onEvent = { event in
                switch event {
                case .controllerStatus(let report):
                    DispatchQueue.main.async { MainActor.assumeIsolated { feed?.receive(report) } }
                case .operationFinished(let opID, let ok, let detail):
                    if opID.hasPrefix(EngineLeaseSource.opPrefix) { leases?.handle(event) }
                    else { remote?.noteOperationFinished(opID: opID, ok: ok, detail: detail) }
                case .operationResult, .restoredEarly:
                    leases?.handle(event)
                case .padIdentity(let id, let note):
                    // The pad the engine publishes (a trial's too): the Developer reader, run core and judge follow it, never the defaults key.
                    PadIdentityFollow.shared.engineSays(id: id, note: note)
                case .inputChanges(let device, let entries):
                    // The engine's mirror of a controller's input, to its page, in the order it came.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { listedDevices.first { $0.id == device }?.receive(inputChanges: entries) }
                    }
                case .profileSlot(let slot, let tNs):
                    // Developer mode: every reading, with the engine's own time (CLOCK_UPTIME_RAW, the same clock here).
                    DispatchQueue.main.async { MainActor.assumeIsolated { envision.noteProfileSlot(slot, tNs: tNs) } }
                }
            }
            // Events carry the changes; the read at connect brings what was missed while the link was down.
            link.onSignal = { [weak link] signal in
                leases?.noteSignal(signal)
                // A page's subscription lives on the connection: it is asked for again whenever the link is up again.
                if case .connected = signal { DispatchQueue.main.async { MainActor.assumeIsolated { listedDevices.forEach { $0.setEngineLink(up: true) } } } }
                if case .lost = signal { DispatchQueue.main.async { MainActor.assumeIsolated { listedDevices.forEach { $0.setEngineLink(up: false) } } } }
                guard case .connected = signal else { return }
                remote?.editingAgain()                          // the engine's level ended with the old connection
                link?.send(.readStatus) { reply in
                    guard let report = reply.status else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { feed?.receive(report) } }
                }
            }
            // The editing level: the engine switches no profile while Mapping, a learn, Edit layout or a Developer run is open.
            // A listed controller's Mapping mode or Profiles mode holds the same level (one level serves every controller's switcher).
            let others = listed.compactMap(\.mapping)
            let changes = Publishers.MergeMany([envision.objectWillChange.map { _ in () }.eraseToAnyPublisher()]
                                                + others.map { $0.objectWillChange.map { _ in () }.eraseToAnyPublisher() })
            editingSub = changes.sink { [weak envision, weak remote] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        remote?.setEditing((envision?.modeGate.editingLevel ?? false) || others.contains { $0.editingLevel })
                        remote?.setDeveloperRun((envision?.modeGate.devOn ?? false) || others.contains { $0.developerOn })
                    }
                }
            }
            link.start()
        }
    }

    /// The strips this process draws itself (O7f, O7h): one for each listed controller that has TrackPad Shifters, in in-app mode only. In engine mode the
    /// helper process draws the strip (so there is one, whether this app is open or not), and a display-only copy leaves it to the installed app's helper.
    static func makeZoneStrips(mode: GUIMode, listed: [ListedDevice], presenter: () -> ZoneStripPresenting) -> [ZoneStripController] {
        guard mode == .inApp else { return [] }
        var out: [ZoneStripController] = []
        for device in listed where device.description.hasTrackpadShifters {
            guard let model = device.mapping else { continue }
            let strip = ZoneStripController(presenter: presenter())
            strip.follow(lights: device.pressLights, mapping: model)
            out.append(strip)
        }
        return out
    }

    // MARK: Listed devices

    /// Which listed devices are plugged in: one registry-only watch of every identity of every listed device. Only this process
    /// has it: the engine never builds an `AppModel`.
    private func startUSBWatch() {
        let ids = listed.flatMap { $0.description.identities.map(\.usbID) }
        guard !ids.isEmpty else { return }
        let watcher = USBPresenceWatcher(ids: ids)
        watcher.onChange = { [weak self] present in
            self?.listed.forEach { $0.update(present: present) }
        }
        usbWatcher = watcher
        watcher.start()
    }

    // MARK: The controller

    /// The control channel and the takeover guard in this process: in-app mode only, also after the E1 fall-back to it. In engine
    /// mode the engine owns both, and this app has no sender.
    private func startLocalController() {
        guard localController == nil else { return }
        // docs/plans/omega-plan.md §5: a control, a link and a takeover are built only for a device whose description has a control channel.
        guard ControlChannelSenders.sinks(for: DeviceRegistry.envision).contains(.envisionProControl) else { return }
        let control = EnvisionProControl()
        let takeover = ControllerTakeover(control: control)
        let controlLink = ControlInterfaceLink()
        localController = LocalController(control: control, takeover: takeover, link: controlLink)
        controllerStatus.attachLocal(control: control, takeover: takeover)
        // The Bragi replies (report 0x01 of the control interface) go to the control channel on its own actor, one hop with the
        // copied bytes: the one path for replies. What the control does not take (a late or stray report) is handed on to the
        // device on the main actor, as it always was, so the raw log keeps showing it.
        monitor.onControlReply = { [weak self] device, bytes in
            ControlActor.post {
                if control.handleInputReport(bytes) { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.passOn(device: device, reportID: UInt32(BragiPacket.inputReportID), bytes: bytes) }
                }
            }
        }
        control.send = { packet in controlLink.send(packet) }
        refreshControlLink()
        // A Profile press just ended: read the slot soon (the controller changes it a moment after the press).
        let status = controllerStatus
        envision.onProfileButtonReleased = { status.refreshProfileSoon() }
        controlStatusSub = envision.$status.sink { status in
            // $status emits before the property changes; hop so the control sees settled state. The hop to the control's
            // actor keeps the order of the changes.
            let active = status == .active
            DispatchQueue.main.async { MainActor.assumeIsolated { ControlActor.post { control.statusChanged(active: active) } } }
        }
        envision.takeoverForDeveloper = takeover
        // The takeover looks at its file and gives back what a dead copy left, once the wiring above is in place.
        ControlActor.post { takeover.start() }
        GDHubAppDelegate.terminationGate = ControllerTerminationGate(takeover: takeover)
        // The Mac going to sleep or waking: give the controller back its settings (the pad's own sleep hook is separate). The
        // handler only posts to the takeover's actor: the restore starts at once, in order with the status changes posted before
        // it, and the notification does not wait for it (as before).
        lifecycleObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            ControlActor.post { takeover.macWillSleep() }
        })
        lifecycleObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            ControlActor.post { takeover.macDidWake() }
        })
    }

    /// Engine and display-only mode: the model follows the engine's status. The file is the one source a display-only copy has, and
    /// the safety net for an event lost in engine mode; both re-read it every 15 s, which also lets a status nobody renews go stale.
    private func startEngineControllerFeed() {
        let feed = EngineControllerFeed(model: controllerStatus)
        // What the engine says of each controller it reads (its own active profile, the app in front) goes to that controller's page.
        let mappings = listed.compactMap { device in device.mapping.map { (id: device.id, model: $0) } }
        feed.onDevices = { devices in
            for m in mappings { m.model.receive(engine: devices.first { $0.id == m.id }) }
        }
        controllerFeed = feed
        let watcher = EngineControllerStatusWatcher { report in
            DispatchQueue.main.async { MainActor.assumeIsolated { feed.receive(report) } }
        }
        watcher.start()
        controllerFileWatcher = watcher
        controllerFeedTask = Task { @MainActor [weak watcher] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                watcher?.refresh()
                feed.tick()
            }
        }
    }

    private func stopEngineControllerFeed() {
        controllerFeedTask?.cancel(); controllerFeedTask = nil
        controllerFileWatcher?.stop(); controllerFileWatcher = nil
        controllerFeed = nil
    }

    /// A report of the control interface that the control channel did not take: on to the module, like any other.
    private func passOn(device: IOHIDDevice, reportID: UInt32, bytes: [UInt8]) {
        guard let route = routes[ObjectIdentifier(device)] else { return }
        route.module.handle(reportID: reportID, bytes: bytes, usagePage: route.usagePage)
    }

    /// The monitor's device list changed: the control's sender and its "is this the linked controller's interface" check
    /// follow it (both are read on the control's actor, so they are handed over, not asked for).
    private func refreshControlLink() {
        guard let local = localController else { return }
        local.link.set(monitor.controlDevice(productId: EnvisionProDevice.linkedProductId))
        local.control.setChannelLinked(monitor.controlDevice(productId: EnvisionProDevice.linkedProductId, only: true) != nil)
    }

    /// Feeds the virtual pad from the controller and ties it to the app and system lifecycle (design §5.6).
    private func wireVirtualPad() {
        let sink = driver.sink
        let driver = driver
        // One async hop per frame onto vhidQueue; the UI path is unchanged.
        let envision = envision
        envision.onFrame = { frame, mapping, stamp in
            sink.submit(frame: frame, mapping: mapping, revision: envision.mappingRevision, tK: stamp.tK, tC: stamp.tC)
        }
        envision.onStatusChange = { status in driver.controllerStatusChanged(status) }

        // The pad must be neutral before the Mac sleeps, and gone as soon as the app quits.
        let sleep = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { driver.neutralNow() }
        }
        let terminate = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { driver.prepareForTermination() }
        }
        lifecycleObservers += [sleep, terminate]

        // This process now owns the pad, so it is also the one writer of the volume-key switch-off (the engine, when it ran,
        // cleared it on its way out). Called only in in-app mode and on a fall-back to it; never twice (`volumeKeys` guards).
        guard volumeKeys == nil else { return }
        let mute = ConsumerKeyMute()
        volumeKeys = mute
        mute.start(mapping: envision.mapping)
        envision.onMappingChange = { m in mute.update(m) }
        let clearOnQuit = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in mute.stop() }
        lifecycleObservers.append(clearOnQuit)
    }
}

/// The control channel, its guard and the sender's device, as one in-app process holds them (in-app mode only).
private struct LocalController {
    let control: EnvisionProControl
    let takeover: ControllerTakeover
    let link: ControlInterfaceLink
}

struct GDHubApp: App {
    /// Only for Cmd-Q: the app waits for the controller to be given back its settings (`ControllerTerminationGate`).
    @NSApplicationDelegateAdaptor(GDHubAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    /// GDHub ▸ Developer (off at first): while off, the Developer, Driver and Layout menus and everything else made for developers are hidden.
    @AppStorage(DeveloperSetting.key) private var developer = false
    /// The device selected in the sidebar (its id). While a listed device is selected the menus that act on the Envision are hidden.
    @AppStorage(DeviceSelection.key) private var selectedDevice = DeviceRegistry.envisionID

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("GDHub") {
            RootView(model: model)
                .frame(minWidth: 900, minHeight: 640)
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                    model.driver.start()
                }
        }
        .defaultSize(width: 1200, height: 860)
        .commands {
            // The app has no editable text field, so ⌘Z is free to undo layout edits (enabled only while editing).
            CommandGroup(replacing: .undoRedo) { UndoCommand(device: model.envision, editor: model.envision.editor) }
            // GDHub ▸ Developer: a tick, off at first.
            CommandGroup(after: .appInfo) {
                Divider()
                Toggle(DeveloperSetting.menuItemTitle, isOn: $developer)
                    .accessibilityIdentifier("app.developer")
                Divider()
            }
            // Controller, then (only while Developer is ticked) Developer, Driver and Layout. While a listed device is selected, the
            // menus that act on the Envision (Controller, Developer, Layout) are hidden, not greyed; the Envision keeps its state.
            let envisionSelected = DeviceSelection.resolved(selectedDevice, listed: model.listed.map(\.id)) == DeviceRegistry.envisionID
            if envisionSelected {
                CommandMenu("Controller") { ControllerCommands(control: model.controllerStatus) }
            }
            if developer {
                if envisionSelected {
                    CommandMenu("Developer") { DeveloperCommands(device: model.envision) }
                }
                CommandMenu("Driver") { DriverCommands(driver: model.driver, device: model.envision, keys: model.controllerStatus) }
                if envisionSelected {
                    CommandMenu("Layout") { LayoutCommands(device: model.envision, editor: model.envision.editor) }
                }
                // A listed controller that has an input monitor: its Developer menu holds the monitor's two items.
                if let listedDevice = selectedListed, listedDevice.inputMonitor != nil {
                    CommandMenu("Developer") { ListedDeveloperCommands(device: listedDevice) }
                }
            }
        }
        // The input monitor in a window of its own (opened from the page's panel or the Developer menu; closing it puts the monitor back on
        // the page). It has no menu entry of its own: the Developer menu is the way to it, and only while GDHub ▸ Developer is ticked.
        Window("Input monitor", id: DevInputMonitorWindow.id) {
            DevInputMonitorWindowRoot(listed: model.listed)
        }
        .defaultSize(width: 760, height: 520)
        .commandsRemoved()
    }

    /// The listed controller selected in the sidebar (nil while the Envision is).
    private var selectedListed: ListedDevice? {
        model.listed.first { $0.id == DeviceSelection.resolved(selectedDevice, listed: model.listed.map(\.id)) }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @AppStorage(DeveloperSetting.key) private var developer = false
    @AppStorage(DeviceSelection.key) private var selectedDevice = DeviceRegistry.envisionID
    var body: some View {
        content
            // Unticking GDHub ▸ Developer also ends Developer mode, Edit layout and Re-learn, if one is on.
            .onChange(of: developer) { _, on in
                if !on {
                    model.envision.endDeveloperTools()
                    model.listed.forEach { $0.endDeveloper() }
                }
            }
            // Leaving a listed controller's page ends its Developer mode (as unticking does); the Envision's mode is not touched.
            .onChange(of: resolvedSelection) { _, now in
                model.listed.filter { $0.id != now }.forEach { $0.endDeveloper() }
            }
    }

    private var content: some View {
        NavigationSplitView {
            // Every registered controller: the Envision, then the listed devices. The selection is saved; an id that names
            // nothing falls back to the Envision.
            List(selection: selection) {
                Section("Devices") {
                    DeviceRow(device: model.envision).tag(DeviceRegistry.envisionID)
                    ForEach(model.listed) { device in
                        ListedDeviceRow(device: device).tag(device.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            if let device = model.listed.first(where: { $0.id == resolvedSelection }) {
                ListedDeviceScreen(device: device)
            } else {
                EnvisionProScreen(device: model.envision, control: model.controllerStatus, hostAudio: model.hostAudio)
            }
        }
    }

    private var resolvedSelection: String {
        DeviceSelection.resolved(selectedDevice, listed: model.listed.map(\.id))
    }

    /// The list's selection: what is stored, resolved; clearing the selection (a click on empty space) keeps the last one.
    private var selection: SwiftUI.Binding<String?> {
        SwiftUI.Binding(get: { resolvedSelection }, set: { if let id = $0 { selectedDevice = id } })
    }
}

private struct DeviceRow: View {
    @ObservedObject var device: EnvisionProDevice

    var color: Color {
        switch device.status {
        case .active: return .green
        case .asleep: return .yellow
        case .receiverIdle: return .orange
        case .disconnected: return .gray
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.displayName)
                Text(device.status.label).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct EnvisionProScreen: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var control: ControllerStatusModel
    @ObservedObject var hostAudio: HostAudioState
    @AppStorage("showInputMonitor") private var showMonitor = true
    @AppStorage(DeveloperSetting.key) private var developer = false

    var body: some View {
        VStack(spacing: 0) {
            ControllerView(device: device, control: control, hostAudio: hostAudio)
                .frame(maxHeight: .infinity)
            // The input monitor, its button and its panel are for developers (GDHub ▸ Developer): hidden, not greyed, otherwise.
            if developer {
                Divider()
                HStack {
                    Button {
                        showMonitor.toggle()
                    } label: {
                        Label(showMonitor ? "Hide input monitor" : "Show input monitor",
                              systemImage: showMonitor ? "chevron.down" : "chevron.up")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                // Developer mode needs the height for the run panel and the drawing; it has its own live strip.
                if showMonitor && device.dev == nil {
                    InputMonitorView(device: device)
                        .frame(height: 220)
                }
            }
        }
        .navigationTitle(device.displayName)
    }
}

/// Menu-bar commands for the layout editor; a view so the items follow edit-mode state.
struct LayoutCommands: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor

    var body: some View {
        Button(editor.isEditing ? "Done (lock layout)" : "Edit layout") {
            if editor.isEditing { device.lockLayout() } else { device.beginEditingLayout() }
        }
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(!editor.isEditing && !device.modeGate.canBeginEditing)
        Button("Cancel editing") { device.cancelEditingLayout() }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            .disabled(!editor.isEditing)
        Menu("Restore layout from backup") {
            let backups = ControlLayout.restorableBackups(limit: 15)
            if backups.isEmpty { Text("No backups yet") }
            ForEach(backups, id: \.self) { url in
                Button(url.deletingPathExtension().lastPathComponent) { device.restoreLayout(from: url) }
            }
        }
        Divider()
        Button("Select all labels") { device.selectAllLabels() }
            .keyboardShortcut("a", modifiers: [.command, .option])
            .disabled(!editor.isEditing)
        Button("Deselect all") { editor.selection = [] }
            .keyboardShortcut("d", modifiers: [.command, .option])
            .disabled(!editor.isEditing || editor.selection.isEmpty)
        Divider()
        ForEach(LayoutEditor.AlignAction.allCases, id: \.self) { action in
            // With Zones showing these align the selected zones; otherwise the selected labels.
            Button("Align: \(action.title)") { device.performAlign(action) }
                .keyboardShortcut(action.shortcutKey, modifiers: [.command, .option])
                .disabled(!device.canPerformAlign(action))
        }
        Divider()
        // Zones: keys are menu commands (the app has no focus target for them); each is enabled only when it does something.
        Button("Remove point") { device.removeSelectedPoint() }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(!device.canRemoveSelectedPoint)
        Button("Close outline") { device.closeRedraw() }
            .keyboardShortcut(.return, modifiers: [])
            .disabled(!device.canCloseRedraw)
        Button("Cancel outline") { device.cancelRedraw() }
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(!device.isEditingZones || editor.redraw == nil)
    }
}

/// Edit > Undo (⌘Z): puts the layout back as it was before the last step, labels and zones. Enabled only while editing with
/// something to undo.
struct UndoCommand: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor

    var body: some View {
        Button("Undo") { device.undoEdit() }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!editor.isEditing || editor.undoStack.isEmpty)
    }
}

/// Controller menu: battery readout, the profile line, "Let GDHub run the controller", "Turn off after ▸" and giving the controller back.
struct ControllerCommands: View {
    @ObservedObject var control: ControllerStatusModel

    var body: some View {
        Text(control.batteryPercent.map { "Battery: \(Int($0.rounded()))%" } ?? "Battery: unknown")
        // Cleared by the control when the controller is not active, like the battery.
        // While GDHub holds the controller (engine mode, the setting on) the bar shows the hold's colour and the slot is not read.
        if let profile = LightColors.profileDisplay(description: control.lights, slot: control.profileSlot, hold: control.hold) {
            Text(profile.menuText)
        }
        // "Let GDHub run the controller": engine mode only (hidden in in-app and display-only modes). Turning it on is the owner's yes to
        // what the hold writes; the menu's give-back below turns it off too.
        if control.holdSettingAvailable {
            Divider()
            Toggle("Let GDHub run the controller", isOn: SwiftUI.Binding(
                get: { control.hold.setting },
                set: { control.setHold($0) }))
                .accessibilityIdentifier("controller.hold")
            // One plain line when the hold is paused or stopped, with its note.
            if let line = control.hold.menuLine { Text(line).font(.caption) }
        }
        // "Turn off after ▸": today's sleep presets in a submenu, the current one ticked. While the controller is changed (a Developer
        // run, or another copy of the app) it is hidden, not greyed.
        let turnOff = TurnOffAfterMenu(setting: control.sleepSetting, hidden: control.sleepControlHidden, busy: control.isBusy,
                                       canChange: control.canChange)
        if !turnOff.isHidden {
            Divider()
            Menu(turnOff.rowTitle) {
                ForEach(turnOff.items, id: \.setting) { item in
                    Toggle(item.title, isOn: SwiftUI.Binding(
                        get: { item.isOn },
                        set: { _ in control.apply(item.setting) }))
                        .disabled(!turnOff.isEnabled)
                }
                if let custom = turnOff.customLine { Text(custom) }
            }
            .accessibilityIdentifier("controller.turnOffAfter")
        }
        if control.showsGiveBack {
            Divider()
            Button("Give the controller back its own settings") { control.giveBack() }
                .disabled(!control.canChange)
                .accessibilityIdentifier("controller.giveBack")
        }
    }
}

/// The Developer menu (shown only while GDHub ▸ Developer is ticked): Developer mode, Edit layout, Learn all (guided) and Re-learn a control….
/// What was in the toolbar and in each control's menu moved here. An item that cannot start now is greyed (a menu-bar item keeps its place).
struct DeveloperCommands: View {
    @ObservedObject var device: EnvisionProDevice
    @AppStorage(DevInputMonitorWindow.showKey) private var showMonitor = true

    var body: some View {
        let gate = device.modeGate
        Toggle("Developer mode", isOn: SwiftUI.Binding(
            get: { device.dev != nil },
            set: { on in
                if on { _ = device.beginDeveloper() }
                else if let dev = device.dev {
                    if dev.isRunning { dev.stop() }
                    device.endDeveloper()
                }
            }))
            .disabled(device.dev == nil && !gate.canBeginDeveloper)
            .accessibilityIdentifier("developer.mode")
        Divider()
        Toggle("Edit layout", isOn: SwiftUI.Binding(
            get: { device.editor.isEditing },
            set: { on in
                if on { device.beginEditingLayout() } else { device.lockLayout() }
            }))
            .disabled(!device.editor.isEditing && !gate.canBeginEditing)
            .accessibilityIdentifier("developer.editLayout")
        Button("Learn all (guided)") { device.startGuidedLearn() }
            .disabled(!gate.learnAllEnabled)
            .accessibilityIdentifier("developer.learnAll")
        Toggle("Re-learn a control…", isOn: SwiftUI.Binding(
            get: { device.isRelearning },
            set: { on in
                if on { _ = device.beginRelearn() } else { device.endRelearn() }
            }))
            .disabled(!device.isRelearning && !gate.canBeginRelearn)
            .accessibilityIdentifier("developer.relearn")
        Divider()
        // D8c's stuck-key measurement: the engine holds F18 for 10 s through the way keys go out (the driver's keyboard), then lets go; with
        // `kill -STOP` on the engine meanwhile, the driver's watchdog must let it go within about 2.25 s.
        Button("Hold a test key for 10 s") {
            device.developerEngine?.holdTestKey(seconds: 10) { ok, why in
                if !ok { NSLog("GDHub: the test key was not held: %@", why ?? "no answer") }
            }
        }
        .disabled(device.developerEngine == nil)
        .accessibilityIdentifier("developer.holdTestKey")
        Divider()
        // The Envision's own input monitor (the panel under its drawing): the same switch as its button, and the same setting.
        Toggle("Input monitor", isOn: $showMonitor)
            .keyboardShortcut("i", modifiers: [.command, .option])
            .accessibilityIdentifier("developer.inputMonitor")
    }
}
