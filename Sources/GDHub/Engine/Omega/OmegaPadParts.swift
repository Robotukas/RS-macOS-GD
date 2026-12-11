import Foundation
import os

/// Everything the engine builds for one controller whose pad it reads itself (docs/plans/omega-plan.md V3.3): the device, its two readers,
/// the leases a listening row takes and the mapping it drives. The Omega is the one today. It is made from the device's description alone
/// (`engineRead`, the identity of its role, the G-key rows of `signals`): nothing here names it.
final class OmegaPadParts: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    /// The defaults key whose list of device ids switches those devices' readers off (read once, at engine start): `["omega"]`.
    static let disabledDevicesKey = "disabledDevices"

    let description: DeviceDescription
    let pad: OmegaPad
    let reader: XInputInterfaceReader
    let keys: KeyListReader
    /// K2c (docs/plans/omega-keys-driver-plan.md): the keys driver's side of the same interface (off by default: `omegaKeysPath` is `shared`), the one place
    /// that decides which source feeds the pad, the client that holds the lasting connection and arms, and the firmware the shared reader last recorded.
    let driverFeed: DriverKeyboardFeed
    let keySource: KeyboardSourceMux
    let receiverKeys: ReceiverKeysClient
    let firmwareStore: ReceiverFirmwareStore
    /// The firmware memory (validated against the description's pin), or nil while none was recorded.
    private(set) var firmware: ReceiverFirmwareMemory?
    /// The shared reader's verdict on the descriptor it last saw: false = not the described one, nil = it has not seen one.
    private(set) var sharedLayoutKnown: Bool?
    private let keysPath: () -> OmegaKeysPath
    private let keysPin: KeyboardReportDecoding.Pin
    private var publishedKeysSource: EngineKeysSource?
    /// Called on the queue when `keysSource` may have changed (the engine refreshes its status).
    var onKeysSourceChange: (() -> Void)?
    let leases: EngineInterfaceLeases
    /// The app's view of this controller's input (docs/plans/omega-plan.md V3-Q5): the pad's hook is set only while a client is subscribed.
    let mirror: InputMirror
    let mirrors: EngineInputMirrors
    /// The mapping this device runs: its factory one (its own Default, `ControlMapping.default` as a whole).
    let mapping: ControlMapping
    /// The keys learned for its learnable controls, as the pad and the mirror have them now (on the queue).
    private(set) var learned = LearnedKeyPlan.none
    private let queue: DispatchQueue

    /// The first described device the engine reads that `disabled` does not name, and has what reading needs; nil when there is none.
    static func plan(descriptions: [DeviceDescription] = DeviceRegistry.all, disabled: Set<String>) -> DeviceDescription? {
        for d in descriptions where d.id != DeviceRegistry.envisionID {
            guard let read = d.engineRead else { continue }
            if disabled.contains(d.id) { log.notice("\(d.id, privacy: .public): disabled by \(disabledDevicesKey, privacy: .public); neither of its interfaces is opened"); continue }
            guard d.identities.contains(where: { $0.role == read.role }), !GKeySources.derive(from: d).isEmpty else {
                log.error("\(d.id, privacy: .public): described for the engine but without an identity or G-key rows; not read")
                continue
            }
            return d
        }
        return nil
    }

    /// The described controllers the engine would read but `disabled` names: neither of their interfaces is opened, and their key silence still
    /// runs once with an empty set (V3.3), which clears what a crashed engine left on the receiver's keyboard service.
    static func disabledReaders(descriptions: [DeviceDescription] = DeviceRegistry.all, disabled: Set<String>) -> [DeviceDescription] {
        descriptions.filter { d in
            d.id != DeviceRegistry.envisionID && disabled.contains(d.id) && d.engineRead != nil && KeyMute.match(for: d) != nil
        }
    }

    static func disabledDevices(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: disabledDevicesKey) ?? [])
    }

    /// `description` must have passed `plan`.
    init(description: DeviceDescription, queue: DispatchQueue, arbiter: PadArbiter, scheduler: SinkScheduler,
         backend: XInputUSBBackend, mapping: ControlMapping, learned: LearnedKeyPlan = .none, gKeySources: [GKeySource]? = nil,
         firmwareStore: ReceiverFirmwareStore? = nil, keysPath: @escaping () -> OmegaKeysPath = { OmegaKeysPath.current() },
         keysScheduler: SinkScheduler? = nil, keysConnector: @escaping ReceiverKeysConnector = ReceiverKeysClient.ioKitConnector) {
        let read = description.engineRead!
        let identity = description.identities.first { $0.role == read.role }!
        let sources = gKeySources ?? GKeySources.derive(from: description)          // O7n: the keys learned for the G-keys are already in them
        self.description = description
        self.queue = queue
        self.mapping = mapping
        let pad = OmegaPad(id: description.id, displayName: description.displayName, queue: queue, arbiter: arbiter, keyScheduler: scheduler)
        self.pad = pad
        let reader = XInputInterfaceReader(queue: queue, backend: backend, scheduler: scheduler, match: read.xinputInterface,
                                           vendorId: identity.vendorId, productId: identity.productId, packetBytes: read.xinputPacketBytes)
        self.reader = reader
        reader.onFrame = { [unowned pad] frame, t in pad.xinput(frame: frame, atNs: t) }
        reader.onOpenChanged = { [unowned pad, unowned reader] open in
            pad.xinputLayoutKnown(reader.layoutKnown)
            pad.xinputOpenChanged(open)
        }
        let keys = KeyListReader(queue: queue, config: KeyListReader.Config(
            vendorId: identity.vendorId, productId: identity.productId, usagePage: read.keyList.usagePage, usage: read.keyList.usage,
            keyListReportID: read.keyList.reportID, descriptorSHA256: read.keyList.descriptorSHA256, sources: sources,
            touch: read.keyList.touch))
        self.keys = keys
        // Both sources reach the pad through the mux (K2c): one place decides which feeds it, and the pad hears every open and close once.
        let mux = KeyboardSourceMux(.init(
            keys: { [unowned pad] reportID, bits, usages in pad.keys(reportID: reportID, bits: bits, usages: usages) },
            touch: { [unowned pad] sample in pad.touch(sample) },
            open: { [unowned pad] open, exclusive in pad.keyboardOpenChanged(open, exclusive: exclusive) },       // O7m: how it was opened is chosen at every open
            layoutKnown: { [unowned pad] known in pad.keyboardLayoutKnown(known) }))
        keySource = mux
        keys.onKeys = { [unowned mux] reportID, bits, usages in mux.keys(from: .shared, reportID: reportID, bits: bits, usages: usages) }
        keys.onTouch = { [unowned mux] sample in mux.touch(from: .shared, sample) }
        pad.setTouch(layout: read.keyList.touch, buttons: description.touchControls.compactMap { description.touchButtons[$0] })
        keys.onOpenChanged = { [unowned mux, unowned keys] open in
            mux.layoutKnown(from: .shared, keys.layoutKnown)
            if open { mux.opened(.shared, exclusive: keys.isExclusive) } else { mux.closed(.shared) }
        }
        // The driver's side (off until `omegaKeysPath` says driver): the firmware memory, the feed over the memory's descriptor, the client.
        let store = firmwareStore ?? ReceiverFirmwareStore(files: DeviceFiles.device(description.id))
        self.firmwareStore = store
        self.keysPath = keysPath
        let pin = KeyboardReportDecoding.Pin(descriptorSHA256: read.keyList.descriptorSHA256, keyListReportID: read.keyList.reportID, touch: read.keyList.touch)
        let feed = DriverKeyboardFeed(pin: pin, sources: sources)
        driverFeed = feed
        let masks = ReceiverKeysClient.touchMask(read.keyList.touch).map { [$0] } ?? []
        let client = ReceiverKeysClient(queue: queue, scheduler: keysScheduler ?? DispatchSinkScheduler(queue: queue), masks: masks, connector: keysConnector,
                                        log: { Self.log.notice("omega: \($0, privacy: .public)") })
        receiverKeys = client
        let remembered = store.load()
        let descriptor = remembered?.validatedDescriptor(pin: pin.descriptorSHA256)
        firmware = descriptor == nil ? nil : remembered
        feed.setDescriptor(descriptor)
        feed.onKeys = { [unowned mux] reportID, bits, usages in mux.keys(from: .driver, reportID: reportID, bits: bits, usages: usages) }
        feed.onTouch = { [unowned mux] sample in mux.touch(from: .driver, sample) }
        feed.onOpenChanged = { [unowned mux] open in
            if open { mux.opened(.driver, exclusive: true) } else { mux.closed(.driver) }
        }
        client.wanted = keysPath
        client.onPush = { [unowned feed] push in feed.receive(push) }
        client.onSnapshot = { [unowned feed] snapshot in feed.receive(snapshot: snapshot) }
        client.onHeld = { [unowned feed] held in feed.setHeld(held) }
        client.onFeedEnded = { [unowned feed] in feed.setHeld(false) }
        self.keysPin = pin
        leases = EngineInterfaceLeases(queue: queue, targets: [description.id: EngineInterfaceLeases.Target(reader: reader)])
        // The mirror reads the pad's frame through the factory bindings (the decoder's canonical frame); it costs the pad's hot path a nil check
        // until a client subscribes, and only then is its sink set.
        let mirror = InputMirror(device: description.id, map: Self.mirrorMap(description, learned))
        // O7h: what a strip shows of a TrackPad Shifter includes its control's label, from the bundled drawing (read once, here; never the owner's files).
        if description.hasTrackpadShifters {
            let drawing = ControlLayout.loadBundled(forDevice: description.id)
            pad.controlLabel = { id in drawing?.control(id: id)?.label ?? id }
        }
        pad.attach(mirror)
        self.mirror = mirror
        pad.setGKeyUsages(Self.keyboardUsages(of: sources))
        pad.setGKeySources(sources)
        pad.setLearned(buttonsByUsage: learned.buttonsByUsage)
        self.learned = learned
        mirrors = EngineInputMirrors(queue: queue, targets: [description.id: mirror])
        // The driver's callbacks that name this object, once it is whole.
        client.firmware = { [unowned self] in self.firmware }
        client.onFactsChanged = { [unowned self] in self.publishKeysSource() }
        client.onTicked = { [unowned self] in self.publishKeysSource() }
        keys.onDescriptorSeen = { [unowned self] seen in self.sharedDescriptorSeen(seen, pin: self.keysPin) }
    }

    /// The mirror's map for a plan: the factory mapping told which controls are buttons of their own now (a learned key's control, as a G-key).
    static func mirrorMap(_ description: DeviceDescription, _ plan: LearnedKeyPlan) -> InputMirrorMap {
        var m = ControlMapping.default
        m.ownButtons = description.ownButtons(plan: plan)
        m.extraControlIDs = description.ownExtraControls
        return InputMirrorMap(mapping: m)
    }

    /// The keyboard-page usages the G-keys own.
    static func keyboardUsages(of sources: [GKeySource]) -> Set<Int> {
        Set(sources.filter { $0.page == KeyListDecoder.keyboardPage }.map(\.usage))
    }

    /// On the queue (O7n). The G-key sources changed (a key learned for a G-key): the reader decodes the next report with them, and the pad knows which
    /// usages the G-keys own and which G-key still has its factory Consumer usage.
    func applyGKeySources(_ sources: [GKeySource]) {
        dispatchPrecondition(condition: .onQueue(queue))
        keys.setSources(sources)
        pad.setGKeySources(sources)
        pad.setGKeyUsages(Self.keyboardUsages(of: sources))
    }

    /// On the queue. The learned keys changed: the pad reads them as buttons from now on, and the mirror reports their controls.
    func applyLearned(_ plan: LearnedKeyPlan) {
        dispatchPrecondition(condition: .onQueue(queue))
        learned = plan
        pad.setLearned(buttonsByUsage: plan.buttonsByUsage)
        mirror.setMap(Self.mirrorMap(description, plan))
    }

    /// On the queue. Opens nothing until the receiver is there.
    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        Self.log.notice("\(self.description.displayName, privacy: .public): reading its game pad (Xbox-protocol interface, IN endpoint only) and its keyboard interface (its own keys; exclusive first, shared if macOS refuses)")
        reader.start()
        keys.start()
        receiverKeys.start()                                  // reads the switch every 2 s; connects and arms only when it says `driver`
    }

    /// On the queue. Closes both readers (the interface is destroyed once).
    func stop() {
        dispatchPrecondition(condition: .onQueue(queue))
        reader.stop()
        keys.stop()
        receiverKeys.stop()
        driverFeed.close()
        pad.shutdown()
    }

    // MARK: The keys driver (K2c)

    /// Where the Omega's keys come from now, for the status file.
    var keysSource: EngineKeysSource {
        EngineKeysSource.decide(wants: keysPath(), hasMemory: firmware != nil, sharedLayoutKnown: sharedLayoutKnown, driver: receiverKeys.facts)
    }

    private func publishKeysSource() {
        let now = keysSource
        guard now != publishedKeysSource else { return }
        if let was = publishedKeysSource?.kind, was != now.kind {
            Self.log.notice("omega: keys source \(was.rawValue, privacy: .public) -> \(now.kind.rawValue, privacy: .public)\(now.reason.map { " (" + $0 + ")" } ?? "", privacy: .public)")
        }
        publishedKeysSource = now
        onKeysSourceChange?()
    }

    /// On the queue: the shared reader read the interface's descriptor. Under the pinned one it is the firmware the driver is later armed against: written
    /// down (atomically, when it changed) together with the receiver's `bcdDevice`, and the feed decodes with it from now on.
    func sharedDescriptorSeen(_ seen: KeyListReader.DescriptorObservation, pin: KeyboardReportDecoding.Pin) {
        sharedLayoutKnown = seen.pinned
        if seen.pinned, let d = seen.descriptor {
            if let memory = ReceiverFirmwareMemory(bcdDevice: seen.bcdDevice, descriptor: d), let valid = memory.validatedDescriptor(pin: pin.descriptorSHA256) {
                if firmwareStore.record(memory) {
                    Self.log.notice("omega: receiver firmware remembered: bcdDevice 0x\(String(memory.bcdDevice, radix: 16), privacy: .public), keyboard descriptor \(memory.descriptorLength) bytes")
                }
                firmware = memory
                driverFeed.setDescriptor(valid)
            } else {
                Self.log.error("omega: receiver firmware not remembered: the registry gave no bcdDevice")
            }
        }
        publishKeysSource()
    }

    /// On the queue, before the Mac sleeps: every key the driver feed told the pad is let go (the pad's own wake clears the rest), and no wake check is
    /// left running.
    func keysWillSleep() {
        driverFeed.letGoAll()
        receiverKeys.willSleep()
    }

    /// On the queue, after a wake: 3 s later the flow is checked (a kick if the packet count has not moved, then the status).
    func keysDidWake() { receiverKeys.didWake() }

    /// The push delay window as one log fragment (nil: no push since the last call); on the queue.
    func collectKeysMeterText() -> String? {
        driverFeed.collectDelays()?.logText
    }
}
