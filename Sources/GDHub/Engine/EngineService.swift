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

    private let dext: DextClient
    private let sink: VirtualPadSink
    private let core: EngineCore
    private let presence: ControllerPresence
    private let reader: GamepadHIDReader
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
    /// P2: whether the controller-hold is engaged (on `vhidQueue`). While it is, the engine drives the mapping with the paddles and SAX keys
    /// composed (`ProfileComposer.forHold`), never the stored one.
    private var holdEngaged = false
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
        let profiles = EngineProfiles(shared: mapping, mapping: store, queue: controlQueue)
        self.profiles = profiles
        core = EngineCore(queue: vhidQueue, dext: client, sink: padSink, scheduler: DispatchSinkScheduler(queue: vhidQueue),
                          mapping: profiles.composed(holdEngaged: false), options: options)
        presence = ControllerPresence(queue: vhidQueue)
        reader = GamepadHIDReader(queue: vhidQueue, presence: presence, core: core, stat: stat)
        reader.ring = ring
        let readerRef = reader
        tapSupervisor.engineFrames = { readerRef.framesSeen }
        let watch = LiveWatch()                                  // T7: the engine's shadow of the driver's output (F6)
        reader.liveWatch = watch
        tapSupervisor.liveWatch = watch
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
        let controllerHost: EngineControllerHost? = options.foreground ? nil
            : EngineControllerHost(send: { packet in if4.sendOutputReport(packet) }, holdStore: .standard)
        self.controllerHost = controllerHost
        let up = linkUp
        let connections = Locked(0)
        let statusNow: () -> EngineControllerStatus = {
            var r = EngineControllerStatus()
            r.pid = instance.pid
            r.instanceID = instance.description
            r.linkUp = up.get()
            r.connections = connections.get()
            r.interfaceFour = if4.snapshot()
            controllerHost?.statusFill(&r)                      // C3: the control channel's part (holds it, on, console user, battery ...)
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
        // P2: software mode in the frames (a lapse of the hold) and the hold being engaged (the paddles and SAX keys go through the App path).
        if let controllerHost {
            reader.onFrameEdges = { change, _ in
                if change.contains(.softwareModeOn) { controllerHost.softwareModeChanged(on: true) }
                else if change.contains(.softwareModeOff) { controllerHost.softwareModeChanged(on: false) }
            }
        }
        let host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: statusNow, commands: controllerHost, leases: controllerHost))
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
            guard let self, let pad = self.sink.createdPad else { return .none }
            switch MapBlobEncoder.encode(self.core.mapping, identity: pad.identity, spec: pad.spec, revision: revision,
                                         axisDeadband: self.sink.axisDeadband, triggerDeadband: self.sink.triggerDeadband) {
            case .blob(let b): return .blob(b, spec: pad.spec)
            case .unsupported(let why): return .unsupported(why)
            }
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
            self?.core.controllerStatus(status)
            self?.controllerHost?.presenceChanged(status)          // the control is on while the receiver is active (and interface 4 is there)
        }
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

        vhidQueue.async { [self] in
            core.start()
            reader.start()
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
        controllerHost?.onHoldEngaged = { [weak self] on in
            guard let self else { return }
            self.vhidQueue.async { self.holdEngaged = on; self.applyMapping() }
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
                              willSleep: { [weak self] in self?.core.neutral() },
                              didWake: { [weak self] in
                                  self?.presence.didWake(); self?.tapSupervisor.didWake()
                                  self?.controllerHost?.macDidWake()
                              },
                              wakeOffFrame: { [weak self] in self?.volumeKeys.didWake() },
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
        core.setMapping(profiles.composed(holdEngaged: holdEngaged))
        tapSupervisor.invalidateMapping()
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
            restoreController: { [self] budget in
                guard let host = controllerHost else { return }
                let r = host.restoreBeforeExit(budget: budget)
                Self.log.notice("shutdown: controller restore \(String(describing: r), privacy: .public)")
            },
            clearVolumeKeys: { [self] in
                volumeKeys.stop()                          // clears UserKeyMapping (waits at most 1 s); not on vhidQueue
            },
            stopEndpoints: { [self] in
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
