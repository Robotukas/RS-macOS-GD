import Foundation
import os

/// Builds and owns the engine's moving parts: queues, dext client, pad sink, HID reader, presence, power, mapping
/// watcher, throttle check and signal handling. No AppKit anywhere in this process.
final class EngineService: @unchecked Sendable {
    static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    private static let latencyLog = Logger(subsystem: "com.interlinked.gdhub", category: "latency")

    let options: EngineOptions
    /// Serial, user-interactive: HID manager, dext client, sink and its timers, poller, presence, all core state.
    let vhidQueue = DispatchQueue(label: "com.interlinked.gdhub.vhid", qos: .userInteractive)
    private let controlQueue = DispatchQueue(label: "com.interlinked.gdhub.control", qos: .userInitiated)
    private let meterQueue = DispatchQueue(label: "com.interlinked.gdhub.enginemeter", qos: .utility)
    /// C2: the controller status file's writer (its own queue; never `vhidQueue`).
    private let controllerStatusQueue = DispatchQueue(label: "com.interlinked.gdhub.ctlstatus", qos: .utility)
    /// P4: the front-app watcher's own queue (a window list once a second; never `vhidQueue`), and P5: the switcher's.
    private let frontAppQueue = DispatchQueue(label: "com.interlinked.gdhub.frontapp", qos: .utility)
    private let switchQueue = DispatchQueue(label: "com.interlinked.gdhub.switcher", qos: .userInitiated)

    private let dext: DextClient
    private let sink: VirtualPadSink
    /// D8: the driver's keyboard and mouse (docs/plans/driver-keyboard-mouse-plan.md): the sink the poster sends through, the two devices, and what the
    /// status file says of them (a copy under a lock: the status is built off `vhidQueue`).
    private let driverSink: DriverHIDSink
    private let keyDevices: KeyDevices
    private let keySnapshot = Locked(KeyDevicesSnapshot())
    private let core: EngineCore
    /// The PlayStation pad trial (`EngineCommand.padTrial`), and what the status says of the published pad.
    private let padTrial: PadTrialController
    private let padReadout = Locked<(id: String?, note: String?, device: String?)>((nil, nil, nil))
    private let presence: ControllerPresence
    /// K: keys and mouse from the controls (docs/plans/app-profiles-plan.md): the poster (its own queue) and the router the frame path calls.
    private let poster: OutputPoster
    private let router: OutputRouter
    private let reader: GamepadHIDReader
    /// docs/plans/omega-plan.md §4: which controller drives the one pad, and what it does to the engine when that changes. With only the
    /// Envision registered (no controller that the engine reads besides it, or `disabledDevices` names it) it never stands in the way.
    private let arbiter: PadArbiter
    /// PS5a: the pad shows the identity of the controller that drives it (docs/plans/ps-pad-identity-plan.md). nil with the Envision alone.
    private var identityPolicy: DriverPadIdentity?
    private let padEffects: EnginePadEffects
    private let omega: OmegaPadParts?
    /// docs/plans/omega-plan.md §5, V3-Q2: the Omega's view of the one profile library (its own profiles only, its own active profile and state
    /// file; its Default is its factory mapping until the owner makes a profile), and the switcher that follows the game in front for it (V3-Q8).
    private let omegaProfiles: EngineProfiles?
    private let omegaSwitcher: ProfileSwitcher?
    /// The app's Developer-run level (`EngineCommand.setDeveloperRun`), apart from the editing level: it alone holds the trackpad back (O7d).
    private let developerRunLevel = EditingLevel(key: "developerRun")
    private let omegaSwitchQueue = DispatchQueue(label: "com.interlinked.gdhub.switcher.omega", qos: .userInitiated)
    /// docs/plans/omega-plan.md V3.3, O3b: the Omega's key silence (a G-key's digit is switched off only while its profile maps that G-key), its G-key
    /// sources, and, for a controller of that kind that `disabledDevices` names, the one clear of what a crashed engine left.
    private let omegaKeyMute: KeyMute?
    /// The Omega's G-key sources now: the description's, with the keys learned for its G-keys applied (O7n). Read from any queue.
    private let omegaGKeySources: Locked<[GKeySource]>
    /// docs/plans/omega-plan.md O7b: the keys learned for the Omega's paddles, side buttons and touchpad (`devices/omega/learned-keys.json`, written
    /// by the app, watched here), as the plan the pad, the mirror, the mapping and the key silence work from.
    private let omegaLearnedStore: LearnedKeysStore?
    private let omegaLearnedPlan: Locked<LearnedKeyPlan>
    private var omegaLearnedWatcher: LearnedKeysWatcher?
    private let leftoverKeyMutes: [(keyMute: KeyMute, owning: Set<UInt64>)]
    private let deviceStatus = Locked<[EngineDeviceStatus]?>(nil)
    /// The app the engine last saw in front (what each controller's page shows beside its profile; its game picks that controller's profile).
    private let frontAppReadout = Locked<FrontAppReadout?>(nil)
    private let poller: DextStatusPoller
    private let tapSupervisor: TapSupervisor
    private let statusPublisher: TapStatusPublisher
    private let stat = CallbackStat()
    private let throttle: ThrottleCheck
    /// C2: the receiver's interface 4, open for input only (it sends nothing); the link the app talks to; the status file.
    private let interfaceFour: InterfaceFourReader
    /// C3: the control channel and the takeover guard (nil in a `--engine-foreground` run: it sends nothing, so it can never be a
    /// second sender next to the app), and the console-user check that gates what they send.
    private let controllerHost: EngineControllerHost?
    private var consoleGate: ConsoleUserGate?
    private let linkHost: EngineLinkHost
    private let linkUp = Locked(false)
    private let controllerStatus: EngineControllerStatusPublisher
    private var linkListener: EngineXPCListener?
    private let store = MappingStore.envisionPro
    /// P4: the mapping file's learned bindings with the profiles file and the active profile, watched (`ProfileComposer` inside).
    private let profiles: EngineProfiles
    /// P5: Profile's short press, Profile + G1...G5 and the app in front switch the active profile; the app's "editing" level holds them.
    private let switcher: ProfileSwitcher
    private var frontApp: FrontAppWatcher?
    /// P2: whether the controller-hold is engaged (on `vhidQueue`). While it is, the engine drives the mapping with the paddles and SAX keys
    /// composed (`ProfileComposer.forHold`), never the stored one.
    private var holdEngaged = false
    /// The Omega's keyboard interface is held exclusively by the engine (docs/plans/omega-plan.md, O7m). On `vhidQueue`.
    private var omegaKeysExclusive = false
    /// Switches off the volume function of a remapped G2-G4. Its own queue; the engine is its one writer in engine mode.
    private let volumeKeys = ConsumerKeyMute()
    private var power: PowerObserver?
    private var signalSources: [DispatchSourceSignal] = []
    private var meterTimer: DispatchSourceTimer?
    private var lastSnapshot = LatencySnapshot()        // meterQueue
    private let logEverySeconds: Int

    init(options: EngineOptions) {
        self.options = options
        logEverySeconds = options.latencyLog ? 2 : 10
        let client = DextClient(queue: vhidQueue, supervised: true)      // the TapSupervisor below owns the forwarding state
        dext = client
        let ring = FrameRing()
        tapSupervisor = TapSupervisor(queue: vhidQueue, dext: client,
                                      parity: ParitySampler(ring: ring, log: { EngineService.log.error("\($0, privacy: .public)") }))
        var config = VirtualPadSink.Config()
        config.maxRateHz = VirtualPadSink.runtimeMaxRateHz()
        config.xlateCore = VirtualPadSink.runtimeXlateCore()
        let padSink = VirtualPadSink(queue: vhidQueue, transport: client, config: config)
        sink = padSink
        let mapping: ControlMapping
        do { mapping = try store.loadStrict() } catch {
            // Lenient on purpose (the pad must work); the unreadable file is left alone for the GUI to move aside.
            EngineService.log.error("mapping file cannot be read (\(String(describing: error), privacy: .public)); running with defaults")
            mapping = .default
        }
        // The one profile library is the Envision's file (`ProfilesStore.envisionPro`); this is the Envision's view of it, with its own state and marker.
        let profiles = EngineProfiles(shared: mapping, device: DeviceRegistry.envisionID, mapping: store, profiles: .envisionPro,
                                      state: .forDevice(.envision), marker: .forDevice(.envision), queue: controlQueue)
        self.profiles = profiles
        let switcher = ProfileSwitcher(profiles: profiles, queue: switchQueue)
        self.switcher = switcher
        let keySink = DriverHIDSink(queue: vhidQueue, transport: client)
        driverSink = keySink
        let keys = KeyDevices(queue: vhidQueue, transport: client, sink: keySink, scheduler: DispatchSinkScheduler(queue: vhidQueue),
                              capabilities: { client.capabilities })
        keyDevices = keys
        let engineCore = EngineCore(queue: vhidQueue, dext: client, sink: padSink, scheduler: DispatchSinkScheduler(queue: vhidQueue),
                                    mapping: profiles.composed(holdEngaged: false), options: options, keyDevices: keys,
                                    conflictWatcher: PadConflictWatcher())
        core = engineCore
        padTrial = PadTrialController(core: engineCore, scheduler: DispatchSinkScheduler(queue: vhidQueue))
        presence = ControllerPresence(queue: vhidQueue)
        let outputPoster = OutputPoster(sink: CGEventSink(), driverSink: keySink, journal: HeldJournalFile())
        poster = outputPoster
        router = OutputRouter(poster: outputPoster)
        reader = GamepadHIDReader(queue: vhidQueue, presence: presence, core: core, stat: stat)
        reader.ring = ring
        reader.outputRouter = router
        let readerRef = reader
        tapSupervisor.engineFrames = { readerRef.framesSeen }
        let watch = LiveWatch()                                  // T7: the engine's shadow of the driver's output (F6)
        reader.liveWatch = watch
        tapSupervisor.liveWatch = watch
        // docs/plans/omega-plan.md §4: the arbiter decides which controller drives the one pad. A controller the engine reads itself besides the
        // Envision (the Omega, unless `disabledDevices` names it) is registered here; with none, the arbiter has the Envision alone and never
        // stands in the way: its gate and its activity check are not even installed.
        let omegaPlan = OmegaPadParts.plan(disabled: OmegaPadParts.disabledDevices())
        let effects = EnginePadEffects(router: router, poster: outputPoster, core: engineCore, supervisor: tapSupervisor)
        padEffects = effects
        var padDevices = [PadArbiter.Device(id: DeviceRegistry.envisionID, displayName: DeviceRegistry.envision.displayName, hasDriverPath: true)]
        if let omegaPlan { padDevices.append(PadArbiter.Device(id: omegaPlan.id, displayName: omegaPlan.displayName, hasDriverPath: false)) }
        let padArbiter = PadArbiter(devices: padDevices, scheduler: DispatchSinkScheduler(queue: vhidQueue), effects: effects)
        arbiter = padArbiter
        // A pad the options publish by hand (`--publish-pad`, `--switch-pad-after`) is the owner's explicit choice: the driver's identity never replaces it.
        if padArbiter.hasRivals, options.publishPad == nil, options.switchPadAfter == nil {
            identityPolicy = DriverPadIdentity(core: engineCore, scheduler: DispatchSinkScheduler(queue: vhidQueue),
                                               declared: { id in DeviceRegistry.all.first { $0.id == id }?.declaredPadIdentity })
        }
        if padArbiter.hasRivals {
            let envisionID = DeviceRegistry.envisionID
            reader.driveGate = padArbiter.gate(for: envisionID)
            reader.activity = ControllerActivityDetector()
            reader.onActivity = { [weak padArbiter] in padArbiter?.activity(envisionID) }
        }
        var deviceSelectors: [String: ProfileSelecting] = [:]       // each other controller's switcher, for `selectDeviceProfile`
        var keyProbeTargets: [String: EngineKeyMuteProbe.Target] = [:]      // each controller's key silence, for a Developer check's `keyMuteProbe`
        if let omegaPlan {
            let cable = omegaPlan.identities.filter { $0.role.hasPrefix("cable") }.map(\.productId)
            // The Omega's own files (`devices/omega/...`, read only here: a missing or unreadable mapping file is its factory mapping, and nothing
            // of the Omega is written until the owner makes a profile of its own).
            let omegaFiles = DeviceFiles.device(omegaPlan.id)
            let omegaStore = MappingStore(files: omegaFiles, factory: .default)
            let learnedStore = LearnedKeysStore(files: omegaFiles, groups: omegaPlan.learnableGroups)
            let firstLearned = learnedStore.load()
            let firstPlan = LearnedKeyPlan(groups: omegaPlan.frameGroups, keys: firstLearned)
            let firstSources = GKeySources.derive(from: omegaPlan, learned: firstLearned)
            omegaLearnedStore = learnedStore
            omegaLearnedPlan = Locked(firstPlan)
            // O7: its mapping file is watched too (the watcher makes `devices/omega/` when there is none), as the Envision's is.
            let own = EngineProfiles(shared: omegaStore.load(), device: omegaPlan.id, mapping: omegaStore, profiles: .envisionPro,
                                     state: .forDevice(omegaFiles), marker: .forDevice(omegaFiles), watchesMapping: true, queue: controlQueue)
            omegaProfiles = own
            own.setKeyControls(ownButtons: omegaPlan.ownButtons(plan: firstPlan), extra: omegaPlan.ownExtraControls,
                               ownDefaults: omegaPlan.ownDefaultOutputs, announces: false)
            // One editing level for both controllers' switchers: the app's Mapping mode (or Profiles mode) on either page holds it, and nothing
            // switches a profile under it.
            let ownSwitcher = ProfileSwitcher(profiles: own, queue: omegaSwitchQueue, editing: switcher.editing)
            omegaSwitcher = ownSwitcher
            deviceSelectors[omegaPlan.id] = ownSwitcher
            let parts = OmegaPadParts(description: omegaPlan, queue: vhidQueue, arbiter: padArbiter,
                                      scheduler: DispatchSinkScheduler(queue: vhidQueue),
                                      backend: XInputUSBHostBackend(queue: vhidQueue, seenNotRead: cable),
                                      mapping: own.composed(), learned: firstPlan, gKeySources: firstSources)
            parts.pad.deliver = { [router, engineCore] frame, t in
                if router.isActive { router.step(frame) }
                // O7e: with Button Shifter layers in play the pad runs the mapping of this frame (Base with the picks of the layers the controls that are
                // down are latched to), and its number goes into the revision, so a frame equal to the last is dropped only under the same mapping.
                if let layered = router.layered {
                    engineCore.sink.submit(frame: frame, mapping: layered.mapping, revision: engineCore.mappingRevision &* 4096 &+ (layered.id & 4095), tK: t, tC: t)
                } else {
                    engineCore.sink.submit(frame: frame, mapping: engineCore.mapping, revision: engineCore.mappingRevision, tK: t, tC: t)
                }
            }
            // O7d: the touchpad as a trackpad: its mouse output goes through the poster (its gates, its permission rules), never while a Developer
            // pad trial runs, and what it does is the Omega's active profile's (pushed whenever the composed mapping changes).
            parts.pad.trackpad = TrackpadDriver(poster: outputPoster)
            parts.pad.trackpadSuspended = { [engineCore] in engineCore.padTrialActive }
            parts.pad.setTouchPlan(TouchPlan(mapping: own.composed(), halves: omegaPlan.touchControls))
            // O7f: TrackPad Shifters: while one is held the touchpad is its zones; their keys and clicks go through the same poster as a button's.
            parts.pad.zones = TrackpadZoneRunner(poster: outputPoster)
            parts.pad.setZoneMapping(own.composed())
            omega = parts
            let sources = firstSources
            let liveSources = Locked(sources)
            omegaGKeySources = liveSources
            // O7e: the keys the controls send by themselves, which the engine types where a Button Shifter layer leaves a bound control "as sent".
            router.setOwnKeys(OwnKeys.make(sources: sources, learned: firstPlan.controlUsages), media: OwnKeys.media(sources: sources))
            // O7m: while the engine holds the receiver's keyboard interface exclusively it types every control's own key itself (the router), a
            // G-key that arrived as its factory media key types that (the pad answers which), and a key no control owns goes out as itself.
            router.ownMediaHeld = { [pad = parts.pad] id in pad.isHeldViaConsumer(control: id) }
            // The router serves one controller's mapping at a time: the own keys are typed for the Omega's alone (the effects say whose it is, just
            // before the router takes it).
            let omegaMappingInForce = Locked(false)
            let omegaID = omegaPlan.id
            router.ownKeysApply = { _ in omegaMappingInForce.get() }
            effects.onMappingDevice = { id in omegaMappingInForce.update { $0 = (id == omegaID) } }
            parts.pad.unowned = UnownedKeyForwarder(poster: outputPoster)
            // The key silence is built over the description's own sources (every usage a G-key can arrive as by default stays its to take off again);
            // a key learned for a G-key is added to what it owns (`KeyMute.owning`).
            let keyMute = KeyMute.match(for: omegaPlan).map { KeyMute(match: $0, sources: GKeySources.derive(from: omegaPlan), watcher: KeyServiceWatcher(match: $0)) }
            omegaKeyMute = keyMute
            if let keyMute { keyProbeTargets[omegaPlan.id] = EngineKeyMuteProbe.Target(keyMute: keyMute, sources: { liveSources.get() }) }
        } else {
            omega = nil
            omegaProfiles = nil
            omegaSwitcher = nil
            omegaKeyMute = nil
            omegaGKeySources = Locked([])
            omegaLearnedStore = nil
            omegaLearnedPlan = Locked(.none)
        }
        // A controller the engine reads but `disabledDevices` names: its key silence runs once with an empty set (start) and clears a leftover.
        leftoverKeyMutes = OmegaPadParts.disabledReaders(disabled: OmegaPadParts.disabledDevices()).compactMap { d in
            // The keys learned for its controls are cleared too (a crashed engine may have left them switched off).
            let keys = LearnedKeysStore(files: DeviceFiles.device(d.id), groups: d.learnableGroups).load()
            let learned = LearnedKeyPlan(groups: d.frameGroups, keys: keys)
            return KeyMute.match(for: d).map {
                (KeyMute(match: $0, sources: GKeySources.derive(from: d), watcher: KeyServiceWatcher(match: $0)),
                 KeyMute.owning(plan: learned, sources: GKeySources.derive(from: d, learned: keys)))
            }
        }
        // The Driver menu (a separate process) reads this file; the write is off vhidQueue, and only when the report changed.
        let publisher = TapStatusPublisher(queue: controlQueue)
        statusPublisher = publisher
        tapSupervisor.statusSink = { report in publisher.update(report) }
        poller = DextStatusPoller(queue: vhidQueue, dext: client, sink: padSink, latencyLogEvery: logEverySeconds)
        throttle = ThrottleCheck(queue: vhidQueue)
        // C2 (controller-in-engine-plan): what the status file says is pulled from these, so a change anywhere only has to say "changed".
        let instance = EngineInstanceID.current()
        let if4 = InterfaceFourReader()
        // The engine is the only sender: the control's sender is the interface-4 reader's one output call.
        // docs/plans/omega-plan.md §5: only a device whose description has a control channel gets a sender (the Envision's; the Omega's has none).
        let envisionSenders = ControlChannelSenders.sinks(for: DeviceRegistry.envision)
        let controllerHost: EngineControllerHost? = options.foreground ? nil
            : !envisionSenders.contains(.engineControllerHost) ? nil
            : EngineControllerHost(send: { packet in if4.sendOutputReport(packet) }, holdStore: .standard)
        self.controllerHost = controllerHost
        let up = linkUp
        let connections = Locked(0)
        let snapshot = keySnapshot
        let padReadout = padReadout
        let devicesSnapshot = deviceStatus
        let statusNow: () -> EngineControllerStatus = {
            var r = EngineControllerStatus()
            r.pid = instance.pid
            r.instanceID = instance.description
            r.linkUp = up.get()
            r.connections = connections.get()
            let posting = outputPoster.status
            let devices = snapshot.get()
            r.keysNeeded = posting.needed
            r.keysAllowed = posting.canSend                       // "keys can be sent now": true on the driver path
            r.keysPath = KeysPath.decide(driverConnected: devices.connected, deviceBits: devices.bits, devicesUp: posting.driver,
                                         permission: posting.allowed)
            r.keyboardDevice = devices.keyboard
            r.mouseDevice = devices.mouse
            r.interfaceFour = if4.snapshot()
            controllerHost?.statusFill(&r)                      // C3: the control channel's part (holds it, on, console user, battery ...)
            let pad = padReadout.get()
            r.padIdentity = pad.id
            r.padNote = pad.note
            r.padIdentityDevice = pad.device
            r.devices = devicesSnapshot.get()
            return r
        }
        let ctlPublisher = EngineControllerStatusPublisher(queue: controllerStatusQueue, build: statusNow)
        if4.onChange = { ctlPublisher.changed() }
        if4.onReply = { bytes in controllerHost?.controlReply(bytes) }
        if4.onPresence = { present in controllerHost?.interfaceFourChanged(present: present) }
        controllerHost?.onChange = { ctlPublisher.changed() }
        // The Profile button's release, seen in the frames the pad reader already parses: the control reads the slot soon.
        if let profileButton = controllerHost?.control.lights.profile?.button {
            reader.profileEdge = ProfileReleaseEdge(controlId: profileButton)
            reader.onProfileReleased = { controllerHost?.profileReleased() }
        }
        // The frame edges (`ControllerFrameEdges`) are wired in `start()`: software mode, the hold's silence of G2-G4's media keys and the switching.
        let host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: statusNow, commands: controllerHost, leases: controllerHost,
                                                                                      editing: switcher.editing, input: outputPoster,
                                                                                      testProfiles: profiles, selecting: switcher,
                                                                                      padTrials: padTrial, interfaces: omega?.leases, inputMirrors: omega?.mirrors,
                                                                                      deviceSelecting: deviceSelectors,
                                                                                      developerRun: developerRunLevel,
                                                                                      keyProbes: keyProbeTargets.isEmpty ? nil
                                                                                          : EngineKeyMuteProbe(targets: keyProbeTargets,
                                                                                                               held: { keyProbeTargets.values.contains { $0.keyMute.isHeld } })))
        outputPoster.onStatusChange = { ctlPublisher.changed() }
        // The devices came up or went (on `vhidQueue`): the poster is told which way keys go out, and the status says it.
        keys.onChange = { [weak keys, weak outputPoster] in
            guard let keys else { return }
            snapshot.update { $0 = KeyDevicesSnapshot(connected: keys.driverConnected, bits: keys.hasBits, keyboard: keys.keyboard, mouse: keys.mouse) }
            outputPoster?.setDriverPath(keys.driverUp)
            ctlPublisher.changed()
        }
        // A change the screens show goes to the app as an event at once; the file is written by the same flush.
        ctlPublisher.onSignificantChange = { [weak host] report in host?.broadcast(.controllerStatus(report)) }
        // C3b: each slot reading goes to the app with its time, for Developer mode (the status above carries only the latest value).
        controllerHost?.onProfileSlot = { [weak host] slot, tNs in host?.broadcast(.profileSlot(slot: slot, tNs: tNs)) }
        host.onConnectionsChanged = { [weak host] in
            connections.update { $0 = host?.connectionCount ?? 0 }
            ctlPublisher.changed()
        }
        interfaceFour = if4
        controllerStatus = ctlPublisher
        linkHost = host
        Self.log.notice("virtual pad rate cap \(Int(config.maxRateHz)) Hz")
    }

    func start() {
        let bundle = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        Self.log.notice("engine started pid=\(getpid()) build=\(bundle, privacy: .public) home=\(NSHomeDirectory(), privacy: .public) mapping=\(self.store.url.path, privacy: .public) foreground=\(self.options.foreground)")

        core.onConnection = { [weak self] state in
            guard let self else { return }
            if case .connected = state { self.poller.start() } else { self.poller.stop() }
            if case .connected = state { self.tapSupervisor.connection(up: true) } else { self.tapSupervisor.connection(up: false) }
        }
        presence.onInterface = { [weak self] up in self?.tapSupervisor.controllerInterface(up: up) }
        // T7: the posting gate follows the supervisor (LIVE accepted / left), and an adopted pad that the tap drives is the supervisor's
        // cue to stay LIVE at startup.
        tapSupervisor.onDrive = { [weak self] on in self?.sink.setDriverDrives(on) }
        sink.onGateForcedOpen = { [weak self] in self?.tapSupervisor.gateForcedOpen() }
        tapSupervisor.sinkHasPad = { [weak self] in self?.sink.isPublished ?? false }
        tapSupervisor.padAdopted = { [weak self] in
            self?.sink.createdAdoptedTapPad ?? false
        }
        // T5: what the engine can offer the driver as a mapping (encoded for the pad that exists now), and when it changed.
        tapSupervisor.mappingOffer = { [weak self] revision in
            // docs/plans/omega-plan.md §4: the driver is never offered the mapping of a controller without a driver path, and comes back
            // only after one with a driver path has driven for 2 s (`PadArbiter.offer`). With only the Envision registered it is never set.
            guard let self else { return .none }
            return self.arbiter.offer {
                guard let pad = self.sink.createdPad else { return .none }
                switch MapBlobEncoder.encode(self.core.mapping, identity: pad.identity, spec: pad.spec, revision: revision,
                                             axisDeadband: self.sink.axisDeadband, triggerDeadband: self.sink.triggerDeadband) {
                case .blob(let b): return .blob(b, spec: pad.spec)
                case .unsupported(let why): return .unsupported(why)
                }
            }
        }
        // D4 (PlayStation pad): the published identity and the note go to the app as an event and into the status, on every change.
        core.onPadIdentity = { [weak self] id, note in
            guard let self else { return }
            self.padReadout.update { $0 = (id, note, self.core.padIdentityDevice) }
            self.controllerStatus.changed()
            self.linkHost.broadcast(.padIdentity(id: id, note: note))
        }
        core.onPadState = { [weak self] state in
            if case .published = state {
                self?.tapSupervisor.invalidateMapping()                                   // a new pad: the driver has no mapping for it
                self?.tapSupervisor.padPublished()                                        // adopted a pad the tap drives? stay LIVE
            }
        }
        presence.onChange = { [weak self] status in
            Self.log.notice("controller: \(status.rawValue, privacy: .public)")
            if status == .active { self?.tapSupervisor.controllerActive() }
            // K: a key is not held by a controller that is gone, and the core is told the status: for the controller that drives the pad only
            // (the arbiter does both; with the Envision alone this is exactly what was here).
            self?.arbiter.presence(DeviceRegistry.envisionID, status)
            self?.controllerHost?.presenceChanged(status)          // the control is on while the receiver is active (and interface 4 is there)
            self?.refreshDeviceStatus()
        }
        padEffects.mappingFor = { [weak self] id in
            guard let self else { return .default }
            if id == DeviceRegistry.envisionID { return self.profiles.composed(holdEngaged: self.holdEngaged) }
            return self.omegaProfiles?.composed() ?? self.omega?.mapping ?? .default
        }
        padEffects.onDriverChanged = { [weak self] from, to in
            self?.identityPolicy?.driverChanged(from: from, to: to)
            self?.omega?.pad.driverChanged(from: from, to: to)
            self?.refreshDeviceStatus()
        }
        omega?.pad.onStatusChange = { [weak self] in self?.refreshDeviceStatus() }
        omega?.pad.onExclusiveChange = { [weak self] on in self?.omegaKeysExclusiveChanged(on) }
        omega?.reader.onWantedChanged = { [weak self] _ in self?.refreshDeviceStatus() }       // O7o: the app's Input monitor follows it
        omega?.onKeysSourceChange = { [weak self] in self?.refreshDeviceStatus() }             // K2c: where the keys come from
        // The key silence follows the readers (armed while both are open and receiving) and the G-keys held (never a change mid-press).
        if let keyMute = omegaKeyMute {
            omega?.pad.onArmedChange = { [keyMute] armed in keyMute.setArmed(armed) }
            omega?.pad.onGKeysHeldChange = { [keyMute] held in keyMute.setHeld(held) }
        }
        for leftover in leftoverKeyMutes { leftover.keyMute.clearLeftover(owning: leftover.owning) }
        poller.onLatency = { [weak self] snapshot in
            // utility queue (the poller's own); keep the newest snapshot for the combined meter line
            self?.meterQueue.async { if let snapshot { self?.lastSnapshot = snapshot } }
        }

        installSignalHandlers()

        // C3: who is at the console decides whether this engine may send; read first, so the first "on" already knows.
        if let host = controllerHost {
            let gate = ConsoleUserGate(source: SCConsoleUserSource())
            gate.onChange = { allowed in host.consoleChanged(allowed: allowed) }
            gate.start()
            host.consoleChanged(allowed: gate.allowed)
            consoleGate = gate
        }

        // P2, P5: what the frame path reports, on `vhidQueue` and only when something changed. Set before the reader starts. Software mode goes to
        // the hold (a lapse); the held Profile's silence of G2-G4's media keys goes to `volumeKeys` (a queue of its own, a fast path); the
        // switching goes to the switcher's queue. Nothing here waits.
        reader.onFrameEdges = { [weak self] change, edges in
            guard let self else { return }
            if let host = self.controllerHost {
                if change.contains(.softwareModeOn) { host.softwareModeChanged(on: true) }
                else if change.contains(.softwareModeOff) { host.softwareModeChanged(on: false) }
            }
            // The switching outputs are acted on only while the Envision drives the pad (another controller's game never changes its profile);
            // letting go of the silence always goes through.
            let drives = !self.arbiter.hasRivals || self.arbiter.drives(DeviceRegistry.envisionID)
            if change.contains(.mute), drives || !edges.muteWanted { self.volumeKeys.setTemporary(edges.muteWanted ? ConsumerKeyMute.holdSilenced : []) }
            if change.contains(.profileNext), drives { self.switcher.profileStep() }
            if change.contains(.profileJump), drives { self.switcher.profileJump(position: edges.jumpPosition) }
        }

        // K: the poster reads the permission and lets go of what the last run left held; GDHub in front and the editing level stop it.
        poster.start()
        switcher.editing.addObserver { [poster] on in poster.setEditing(on) }
        developerRunLevel.addObserver { [poster] on in poster.setDeveloperRun(on) }       // O7d: the trackpad is held back by this one, not by the editing level
        // The key silence begins before the readers can open (a reader that opens first would arm it before it runs): it writes nothing until both
        // readers are open and receiving, and clears a mapping a crashed engine left.
        if let omegaProfiles {
            let plan = omegaLearnedPlan.get()
            let sources = omegaGKeySources.get()
            omegaKeyMute?.start(bound: KeyMute.usages(for: omegaProfiles.composed(), sources: sources, learned: plan.controlUsages),
                                owning: KeyMute.owning(plan: plan, sources: sources))
        }
        vhidQueue.async { [self] in
            router.setMapping(core.mapping)
            core.start()
            reader.start()
            omega?.start()                                 // docs/plans/omega-plan.md V3.3: both readers on this queue; nothing opens until the receiver is there
            presence.startTimer()
            tapSupervisor.start()
            statusPublisher.start()                        // rewrites the report file every 30 s on controlQueue
            throttle.start()
            startMeterTimer()
            interfaceFour.start()                          // after the pad path: opens the receiver's interface 4 for input, on its own queue
        }
        // P4: the active profile goes into the status and gives the hold its bar colour, before the controller side starts.
        let firstReport = Locked(true)                              // the first report is what the core was built with: nothing to apply
        profiles.onChange = { [weak self] composed, profile in
            guard let self else { return }
            self.volumeKeys.update(composed)                       // enqueues on its own queue; before the frame-queue hop
            if !firstReport.update({ first in defer { first = false }; return first }) { self.vhidQueue.async { self.applyMapping() } }
            self.controllerHost?.activeProfileChanged(profile)
        }
        profiles.start()
        // The Omega's own profiles (V3-Q2): when its active profile or its library changes while it drives the pad, the pad runs the new mapping. While
        // the Envision drives, the Omega's mapping is taken from here when it drives again (`mappingFor`).
        if let omegaProfiles {
            let first = Locked(true)
            // What GDHub binds is what the key silence switches off, from the first announcement on and at every change of profile or binding.
            omegaProfiles.onChange = { [weak self] composed, _ in
                guard let self else { return }
                let plan = self.omegaLearnedPlan.get()
                let gSources = self.omegaGKeySources.get()
                self.omegaKeyMute?.setBound(KeyMute.usages(for: composed, sources: gSources, learned: plan.controlUsages),
                                            owning: KeyMute.owning(plan: plan, sources: gSources))
                self.vhidQueue.async { self.refreshDeviceStatus() }                  // the page's chip names the profile in force
                if let omega = self.omega {
                    let plan = TouchPlan(mapping: composed, halves: omega.description.touchControls)
                    self.vhidQueue.async { omega.pad.setTouchPlan(plan) }          // O7d: what the touchpad does under the profile in force
                    self.vhidQueue.async { omega.pad.setZoneMapping(composed) }    // O7f: the TrackPad Shifters' zones of the profile in force
                }
                if first.update({ f in defer { f = false }; return f }) { return }
                self.vhidQueue.async { self.applyOmegaMapping() }
            }
            omegaProfiles.start()
            // The learned keys file is watched as the mapping and the profiles files are: a key learned in the app is in force at once.
            if let store = omegaLearnedStore {
                let watcher = LearnedKeysWatcher(store: store, initial: store.load(), queue: controlQueue) { [weak self] keys in self?.applyLearned(keys) }
                watcher.start()
                omegaLearnedWatcher = watcher
            }
        }
        // P4: the app in front, from the window list once a second (off `vhidQueue`). The status carries it; the switcher acts on it.
        let watcher = FrontAppWatcher(queue: frontAppQueue)
        watcher.onChange = { [weak self] app in
            self?.controllerHost?.frontAppChanged(app.readout)
            self?.switcher.frontAppChanged(app)
            self?.omegaSwitcher?.frontAppChanged(app)             // the game in front picks the Omega's profile for that game (V3-Q8), from its own profiles
            self?.frontAppReadout.update { $0 = app.readout }
            self?.vhidQueue.async { self?.refreshDeviceStatus() }
        }
        watcher.onSelfFrontChange = { [weak self] front in self?.poster.setGUIFront(front) }
        watcher.start()
        frontApp = watcher
        controllerHost?.onHoldEngaged = { [weak self] on in
            guard let self else { return }
            self.vhidQueue.async {
                self.holdEngaged = on
                self.applyMapping()
                if !on { self.router.reset(); self.poster.releaseAll(.holdEnded, wait: false) }       // K: the hold ended
            }
        }
        controllerHost?.start()                            // the takeover looks at its in-flight file (a dead copy's restore waits for "on")
        controllerStatus.start()                           // the file exists from here; rewritten on change and every 30 s
        // The link: a Mach service only exists under launchd (a `--engine-foreground` shell copy has none).
        if !options.foreground {
            let l = EngineXPCListener(host: linkHost)
            l.start()
            linkListener = l
            linkUp.update { $0 = true }
            controllerStatus.changed()
        } else {
            Self.log.notice("link: not listening (--engine-foreground has no Mach service)")
        }

        volumeKeys.start(mapping: profiles.composed(holdEngaged: false))   // the engine is up: switch off the volume of mapped G2-G4

        let p = PowerObserver(vhidQueue: vhidQueue,
                              willSleep: { [weak self] in
                                  self?.omega?.keysWillSleep()           // K2c: every key the driver's feed told the pad is let go first
                                  self?.router.reset(); self?.poster.releaseAll(.sleep, wait: true)       // K: key-ups before the Mac sleeps
                                  self?.driverSink.drainPending()      // D8: the poster handed them over with async; this is vhidQueue, so they go now
                                  self?.core.macWillSleep()            // the neutral, then a PlayStation pad's keep-alive stops
                              },
                              didWake: { [weak self] in
                                  self?.core.macDidWake()               // a PlayStation pad's keep-alive starts again
                                  self?.presence.didWake(); self?.tapSupervisor.didWake()
                                  self?.omega?.pad.didWake()               // every controller's presence starts asleep until real reports arrive
                                  self?.omega?.keysDidWake()               // K2c: 3 s on, the driver's flow is checked (D3)
                                  self?.controllerHost?.macDidWake()
                              },
                              wakeOffFrame: { [weak self] in self?.volumeKeys.didWake(); self?.omegaKeyMute?.didWake() },
                              // The controller's restore has its own 2 s budget, apart from the pad's 1 s (best effort).
                              controllerWillSleep: { [weak self] finished in
                                  if let host = self?.controllerHost { host.macWillSleep(finished: finished) } else { finished() }
                              })
        p.start()
        power = p
    }

    /// On `vhidQueue`: the mapping the engine drives is the composed one (the shared bindings with the active profile's outputs), or (the hold
    /// engaged) that with the paddle and SAX keys composed (`ProfileComposer.forHold`); the driver is told it changed either way, so it stands
    /// down or takes over again. The files are never touched.
    private func applyMapping() {
        // Another controller's mapping is its own (V3-Q2: the Envision's profiles never act on it); the Envision's is set when it drives again.
        if arbiter.hasRivals, arbiter.mappingOwner != DeviceRegistry.envisionID { return }
        core.setMapping(profiles.composed(holdEngaged: holdEngaged))
        router.setMapping(core.mapping)                  // K: lets go of what the old mapping held
        tapSupervisor.invalidateMapping()
    }

    /// The learned keys file changed (on `controlQueue`): the plan is kept, the composed mapping and the key silence follow, and the pad and the
    /// mirror read the keys as buttons from now on.
    private func applyLearned(_ keys: LearnedKeys) {
        guard let omega, let omegaProfiles else { return }
        let plan = LearnedKeyPlan(groups: omega.description.frameGroups, keys: keys)
        let sources = GKeySources.derive(from: omega.description, learned: keys)
        guard plan != omegaLearnedPlan.get() || sources != omegaGKeySources.get() else { return }
        omegaLearnedPlan.update { $0 = plan }
        omegaGKeySources.update { $0 = sources }
        Self.log.notice("omega: learned keys now \(plan.entries.map { "\($0.controls.joined(separator: "+")):0x" + String($0.usage, radix: 16) }.joined(separator: ", "), privacy: .public)")
        Self.log.notice("omega: G-keys now \(sources.map { "g\($0.gKey):\($0.page):0x" + String($0.usage, radix: 16) }.joined(separator: ", "), privacy: .public)")
        omegaProfiles.setKeyControls(ownButtons: omega.description.ownButtons(plan: plan), extra: omega.description.ownExtraControls,
                                     ownDefaults: omega.description.ownDefaultOutputs)
        omegaKeyMute?.setBound(KeyMute.usages(for: omegaProfiles.composed(), sources: sources, learned: plan.controlUsages),
                               owning: KeyMute.owning(plan: plan, sources: sources))
        vhidQueue.async { [weak self] in
            omega.applyGKeySources(sources)                                 // O7n: the reader decodes a G-key's learned key from the next report
            omega.applyLearned(plan)
            omega.pad.setZoneMapping(omegaProfiles.composed())              // O7f: a learned control may be a TrackPad Shifter now
            self?.applyOwnKeys(plan)
            self?.applyOmegaMapping()
        }
    }

    /// On `vhidQueue`: the keys the controls send by themselves, for the router (and whether the engine holds the interface exclusively: O7m).
    private func applyOwnKeys(_ plan: LearnedKeyPlan) {
        let sources = omegaGKeySources.get()
        router.setOwnKeys(OwnKeys.make(sources: sources, learned: plan.controlUsages), media: OwnKeys.media(sources: sources),
                          exclusive: omegaKeysExclusive)
    }

    /// On `vhidQueue`: the Omega's keyboard interface is held exclusively now, or is shared or gone (O7m). The key silence follows through the pad's
    /// `onArmedChange` (not armed while exclusive); here the router starts or stops typing every control's own key.
    private func omegaKeysExclusiveChanged(_ on: Bool) {
        guard on != omegaKeysExclusive else { return }
        omegaKeysExclusive = on
        Self.log.notice("omega: the engine \(on ? "holds" : "no longer holds", privacy: .public) the receiver's keyboard interface exclusively; \(on ? "it sends every key itself" : "the key silence is how its keys are held back", privacy: .public)")
        applyOwnKeys(omegaLearnedPlan.get())
    }

    /// On `vhidQueue`: the Omega's profile or library changed: when the Omega's mapping is the pad's, the pad runs the new one (the router lets go of
    /// what the old one held, the driver is told). The files are never touched.
    private func applyOmegaMapping() {
        guard let omega, let omegaProfiles, arbiter.mappingOwner == omega.pad.id else { return }
        core.setMapping(omegaProfiles.composed())
        router.setMapping(core.mapping)
        tapSupervisor.invalidateMapping()
    }

    /// On `vhidQueue`: what the status file says of each controller the engine reads (only while there is more than one).
    private func refreshDeviceStatus() {
        guard arbiter.hasRivals else { return }
        var list = [EngineDeviceStatus(id: DeviceRegistry.envisionID, status: presence.status.rawValue,
                                       driving: arbiter.drives(DeviceRegistry.envisionID), layoutKnown: true)]
        if let omega {
            list.append(EngineDeviceStatus(id: omega.pad.id, status: omega.pad.presence.status.rawValue,
                                           driving: arbiter.drives(omega.pad.id), layoutKnown: omega.pad.layoutKnown,
                                           profile: omegaProfiles?.activeProfile, frontApp: frontAppReadout.get(),
                                           keysExclusive: omega.pad.keysExclusive, padWanted: omega.reader.wantsInterface,
                                           keysSource: omega.keysSource))
        }
        let changed = deviceStatus.update { current -> Bool in
            guard current != list else { return false }
            current = list
            return true
        }
        if changed { controllerStatus.changed() }
    }

    // MARK: Meter (all-frames callback delay)

    /// On vhidQueue: copies the window; sorting and logging happen on the utility queue.
    private func startMeterTimer() {
        let t = DispatchSource.makeTimerSource(queue: vhidQueue)
        t.schedule(deadline: .now() + .seconds(logEverySeconds), repeating: .seconds(logEverySeconds), leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let window = self.stat.collect()
            let prio = LatencyMeter.currentThreadBasePriority()
            let napped = (prio ?? 31) <= 4
            // T3: the dext's own `hop` (user client stamp to pad entry) and `hr` (handleReport) of its last 10 s window.
            // status2 is a call on the dext connection, so it is made here on vhidQueue; nil on a dext without it.
            let shadowText = self.tapSupervisor.shadowText.map { " | " + $0 } ?? ""
            if let o = self.omega {
                let c = o.reader.counters
                let keysText = "keys-source=" + o.keysSource.kind.rawValue + (o.collectKeysMeterText().map { " " + $0 } ?? "")      // K2c: the push delay of the window
                Self.log.notice("omega: \(o.pad.presence.status.rawValue, privacy: .public) driving=\(o.pad.isDriving ? "yes" : "no", privacy: .public) packets=\(c.packets) refused=\(c.refused) keys=\(o.pad.keyChanges) keys-dropped=\(o.pad.droppedKeyChanges) \(keysText, privacy: .public)")
            }
            let dextText = (self.dext.status2()?.meterLogText.map { " | " + $0 } ?? "") + shadowText
            self.meterQueue.async {
                let s = CallbackStat.summary(of: window)
                let l = self.lastSnapshot
                let changed = l.samples > 0
                    ? " | changed-frames n=\(l.samples) total p50/p99/max \(LatencySnapshot.fmt(l.total.p50))/\(LatencySnapshot.fmt(l.total.p99))/\(LatencySnapshot.fmt(l.total.max)) ms posts=\(Int(l.postsHz.rounded()))Hz coalesced=\(Int(l.coalescedPercent.rounded()))%"
                    : ""
                Self.log.notice("meter: \(s.logText, privacy: .public)\(changed, privacy: .public)\(dextText, privacy: .public) napped=\(napped ? "yes" : "no", privacy: .public) vhidPrio=\(prio.map(String.init) ?? "?", privacy: .public)")
            }
        }
        t.resume()
        meterTimer = t
    }

    // MARK: Signals

    /// SIGTERM (bootout, logout, kickstart -k) and SIGINT (terminal), in the order of `EngineShutdownSequence`: give the controller back
    /// its own settings if it is changed (about 4 s at most), clear the volume keys, stop interface 4, the link and the status writer,
    /// then destroy the pad and close the dext connection, and exit 0. This runs on `controlQueue`, never on `ControlActor` or
    /// `vhidQueue`, which the restore and the pad need. launchd respawns the job after any exit unless it was booted out.
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: controlQueue)
            s.setEventHandler { [weak self] in
                guard let self else { exit(0) }
                Self.log.notice("signal \(sig): shutting down")
                self.shutdownSequence().run()
                exit(0)
            }
            s.resume()
            signalSources.append(s)
        }
    }

    private func shutdownSequence() -> EngineShutdownSequence {
        EngineShutdownSequence(
            releaseOutputs: { [self] in poster.shutdown() },
            restoreController: { [self] budget in
                guard let host = controllerHost else { return }
                let r = host.restoreBeforeExit(budget: budget)
                Self.log.notice("shutdown: controller restore \(String(describing: r), privacy: .public)")
            },
            clearVolumeKeys: { [self] in
                volumeKeys.stop()                          // clears UserKeyMapping (waits at most 1 s); not on vhidQueue
            },
            clearOmegaKeys: { [self] in
                omegaKeyMute?.stop()                       // the Omega's G-key silence, cleared the same way (V3.3); not on vhidQueue
            },
            stopEndpoints: { [self] in
                frontApp?.stop()
                if let omega { vhidQueue.sync { omega.stop() } }     // the Xbox-protocol interface is destroyed (once), the keyboard interface cancelled
                interfaceFour.stop()                       // closes interface 4; its own queue
                linkListener?.stop()
                linkUp.update { $0 = false }
                consoleGate?.stop()
                controllerStatus.stop()                    // one last file: link down, interface 4 stopped
            },
            destroyPad: { [self] in
                vhidQueue.sync {
                    reader.stop()
                    tapSupervisor.shutdown()               // INERT first, then the pad is destroyed and the connection closed
                    core.shutdown()
                }
            })
    }
}

/// What the status file says of the driver's keyboard and mouse, copied under a lock when they change.
struct KeyDevicesSnapshot: Equatable, Sendable {
    var connected = false
    var bits = false
    var keyboard = KeyDeviceState.off
    var mouse = KeyDeviceState.off
}
