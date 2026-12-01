import Foundation
import os

/// The controller-hold (docs/plans/app-profiles-plan.md, "P2: the hold in the engine"): while the owner's setting "Let GDHub run the
/// controller" is on, the engine keeps the controller in software mode with the owner's bar colour and G1-G5 reporting, and gives it
/// back its own settings whenever the owner, the Mac or a Developer run needs that.
///
/// It is a long-lived lease of the takeover guard owned by "profiles" (`ControllerLease.holdOwner`): everything it writes goes through
/// the guard's ops, so the in-flight file, the restore and the one-sender rule are the guard's own. This class is the policy around it:
/// when to set up, how, and when to give back.
///
/// - **Sets up** when the setting is on and the controller is on (the receiver active, interface 4 present, this user at the console)
///   and nothing else holds it: at launch, power-on, wake, and again after a lapse. A restore the owner did not ask for (power cycle,
///   launch, retry, wake) ends the guard's lease as it always did; the hold then looks again (`takeoverSettled`) and sets up on a
///   fresh lease, which is "set up again".
/// - **Ends** (gives back, and does not set up again until the reason is gone) on Mac sleep, SIGTERM, the menu's give-back, the setting
///   turned off, a console-user switch-out, a Developer run that changes the controller (the run first has the hold give back and
///   waits; the hold comes back when the run ends) and a stop with a note.
/// - **Set-up steps**, as the plan lists them: (1) read the key table: the first accepted reading is the restore copy (the guard keeps it
///   across the lease's set-ups); a later one is accepted if it equals the copy (the table is written) or the hold's own last table
///   (only read back); anything else stops the hold with a note, it never adopts a changed table; (2) software mode; (3) write the
///   hold's table (the copy with `HoldParameters.tableKeys` at `keep`) and read it back, a difference gives the controller back with a
///   note; (4) keep-alive on, the bar colour (LED index 0), the colour written again every `lightRewriteEvery` seconds.
/// - **Lapses**: the controller leaves software mode by itself. They are seen in the frames (`ControllerFrameEdges`), counted only
///   after bit 0x02 was seen set in this set-up and not during a restore; the hold sets up again at most once per 10 s and stops with a
///   note at three lapses in a minute. More than five set-ups in two minutes (counted on disk, so an engine respawn loop is seen too)
///   pause it with a note.
///
/// Everything here runs on `ControlActor`, in the order things happen. The work that waits for the controller (the set-up, the
/// give-back) is one serial chain; an event that needs it to stop bumps `generation`, which each step of the chain checks.
@ControlActor
final class ControllerHold {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "hold")

    nonisolated let parameters: HoldParameters
    private let takeover: ControllerTakeover
    private let control: EnvisionProControl
    private let store: HoldStore
    private let scheduler: ControlScheduler
    private let now: @Sendable () -> TimeInterval
    private let wallNow: @Sendable () -> TimeInterval

    /// What the hold says of itself; every change goes to `statusSink`.
    private(set) var readout = HoldReadout()
    /// Called on the actor whenever `readout` changes.
    nonisolated(unsafe) var statusSink: (@Sendable (HoldReadout) -> Void)?
    /// Called on the actor when the hold starts or stops being engaged (setting up or held, or giving back): the engine then drives the
    /// pad with the paddles and SAX keys composed (`ControlMapping.composedForHold`).
    nonisolated(unsafe) var onEngagedChange: (@Sendable (Bool) -> Void)?

    /// Work the hold has queued and not finished: tests wait for it to be zero.
    private nonisolated let activity = OSAllocatedUnfairLock(initialState: 0)
    nonisolated var isIdle: Bool { activity.withLock { $0 } == 0 }

    // What the hold waits on.
    private var consoleAllowed = true
    private var sleeping = false
    private var shuttingDown = false
    private var developerWaiting = false

    private var lease: ControllerLease?
    private var leaseTag = 0
    /// Bumped by every event that must stop the set-up in progress; each step of the chain checks it.
    private var generation = 0
    private var work: Task<Void, Never>?
    private var ending = false
    private var engagedSent = false
    /// The bar colour the hold shows: the active profile's (`setBarColour`), the parameters' until the engine says one.
    private var bar: (colour: LEDColor, hex: String, name: String)
    /// The colour the last accepted write put on the bar, while the hold holds; nil until the set-up wrote it.
    private var barLit: LEDColor?

    // Software mode as the frames show it.
    private var bitOn = false
    private var bitSeen = false
    private var lapseTimes: [TimeInterval] = []
    /// Lapses and set-ups since this engine started (the status carries them; see `HoldReadout.lapsesTotal`).
    private var lapsesTotal = 0
    private var setUpsTotal = 0
    private var lastSetUpAt: TimeInterval?
    private var cancelLapseTimer: (() -> Void)?
    /// The table the hold wrote and read back (every byte), while it is written on the controller.
    private var lastWrittenTable: [UInt8]?

    nonisolated init(takeover: ControllerTakeover, control: EnvisionProControl, store: HoldStore = HoldStore(),
                     scheduler: ControlScheduler = .real, parameters: HoldParameters = HoldParameters(),
                     now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                     wallNow: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.takeover = takeover
        self.control = control
        self.store = store
        self.scheduler = scheduler
        self.parameters = parameters
        self.now = now
        self.wallNow = wallNow
        self.bar = (parameters.barColour, parameters.barColourHex, parameters.barColourName)
    }

    // MARK: State

    var setting: Bool { readout.setting }
    var state: HoldReadout.State { readout.state }
    /// The hold is setting up or holds the controller (or is giving it back).
    var isEngaged: Bool { readout.isOn || ending }
    /// The hold has a lease of the guard: a Developer run that changes the controller has to ask it to give way first.
    var isHolding: Bool { lease != nil }

    private func publish() {
        var r = readout
        let t = now()
        r.lapses = lapseTimes.filter { t - $0 < parameters.lapseWindow }.count
        r.lapsesTotal = lapsesTotal
        r.setUpsTotal = setUpsTotal
        if r.isOn {
            r.colour = bar.hex
            r.colourName = bar.name
        } else {
            r.colour = nil
            r.colourName = nil
        }
        readout = r
        statusSink?(r)
        let engaged = isEngaged
        if engaged != engagedSent {
            engagedSent = engaged
            onEngagedChange?(engaged)
        }
    }

    private func setState(_ state: HoldReadout.State, note: String? = nil) {
        readout.state = state
        readout.note = note
        publish()
    }

    // MARK: Inputs

    /// Reads the stored setting and looks at whether to set up. Call once the wiring is done.
    func start() {
        readout.setting = store.loadSetting()
        publish()
        evaluate()
    }

    /// Re-sends the status (the engine's status mirror asks once after it hooked in).
    func publishStatus() { publish() }

    /// The owner's setting (the link's command). Turning it on is the owner's yes to the writes; turning it off gives the controller
    /// back and waits for that. `completion` is called when it is settled.
    func setSetting(_ on: Bool, completion: (@ControlActor () -> Void)? = nil) {
        store.saveSetting(on)
        readout.setting = on
        if on {
            // A stop or a pause ends here: the owner has said yes again.
            if readout.state == .stopped || readout.state == .paused { readout.state = .off; readout.note = nil }
            publish()
            evaluate()
            completion?()
        } else {
            generation += 1
            cancelLapseTimer?(); cancelLapseTimer = nil
            lapseTimes = []
            publish()
            enqueue {
                await self.endLease(restore: true)
                self.setState(.off)
                completion?()
            }
        }
    }

    /// The active profile's colour is the bar's colour (docs/plans/app-profiles-plan.md, P4). While the hold holds, the bar is written again at
    /// once, the same way the set-up writes it (the 30 s rewrite then keeps sending the new colour); while it sets up, the set-up's own
    /// colour step takes it; otherwise it shows at the next set-up. A colour that is already the bar's changes nothing.
    func setBarColour(_ colour: LEDColor, name: String) {
        let hex = String(format: "#%02X%02X%02X", colour.r, colour.g, colour.b)
        guard colour != bar.colour || name != bar.name else { return }
        bar = (colour, hex, name)
        publish()
        guard lease != nil, readout.state == .held || readout.state == .settingUp else { return }
        let gen = generation
        enqueue { await self.writeBarColour(gen) }
    }

    /// On the chain: writes the bar colour if the hold holds and the bar shows another one.
    private func writeBarColour(_ gen: Int) async {
        guard gen == generation, readout.state == .held, let l = lease, !l.isEnded, takeover.lease === l,
              let lighting = takeover.hardware.lighting, barLit != bar.colour else { return }
        let colour = bar.colour
        var colours = [LEDColor](repeating: LEDColor(r: 0, g: 0, b: 0), count: lighting.leds)
        colours[0] = colour
        var lit = await l.perform(.lights(colours))
        if lit.status != ControllerOpStatus.ok, lit.status != ControllerOpStatus.notSent, lit.status != ControllerOpStatus.leaseEnded {
            guard gen == generation else { return }
            lit = await l.perform(.lights(colours))                   // once more, as the set-up does
        }
        if lit.status == ControllerOpStatus.ok { barLit = colour }
        else { Self.log.error("hold: the new bar colour was not accepted (status \(lit.status))") }
    }

    /// The Controller menu's give-back turns the setting off; the takeover's restore (`.menu`) does the rest, and its end of the lease
    /// reaches `leaseEnded`.
    func settingOffForGiveBack() {
        store.saveSetting(false)
        readout.setting = false
        generation += 1
        cancelLapseTimer?(); cancelLapseTimer = nil
        lapseTimes = []
        if lease == nil { readout.state = .off; readout.note = nil }
        publish()
    }

    /// The controller turned on or off (the takeover's hook, after its own reaction).
    func controllerActiveChanged(_ active: Bool) {
        if !active {
            generation += 1
            cancelLapseTimer?(); cancelLapseTimer = nil
            bitOn = false
            bitSeen = false
            // Off and on again is a power cycle: the controller comes back in its own mode with its own table, and the takeover's
            // restore ends the lease. Until then the hold is not holding.
            if readout.isOn, !ending { setState(.off) }
            return
        }
        // A lease with nothing changed has no restore coming: end it so the hold can begin afresh.
        if let l = lease, takeover.lease === l, !takeover.state.isChanged, !ending {
            lease = nil
            leaseTag += 1
            l.end()
        }
        evaluate()
    }

    /// A restore finished or a lease ended with nothing left to restore.
    func takeoverSettled() { evaluate() }

    func consoleChanged(allowed: Bool) {
        consoleAllowed = allowed
        guard !allowed else { evaluate(); return }
        // Another user is at the console: nothing can be sent from here, so the hold ends. The controller is put right (a restore) when
        // this user is back, by the takeover's own pass over the in-flight file.
        generation += 1
        cancelLapseTimer?(); cancelLapseTimer = nil
        enqueue {
            await self.endLease(restore: false)
            if self.readout.isOn { self.setState(.off) }
        }
    }

    /// The Mac is about to sleep: the hold ends (the takeover's restore gives the controller back) and does not set up again until wake.
    func macWillSleep() {
        sleeping = true
        generation += 1
        cancelLapseTimer?(); cancelLapseTimer = nil
    }

    func macDidWake() {
        sleeping = false
        evaluate()
    }

    /// SIGTERM: the controller is given back by the exit restore, and nothing sets up again.
    func beginShutdown() {
        shuttingDown = true
        generation += 1
        cancelLapseTimer?(); cancelLapseTimer = nil
    }

    /// A Developer run that changes the controller is about to ask for its lease: give the controller back and wait for that. The hold
    /// does not set up again until `developerDone`.
    func yieldToDeveloper() async {
        developerWaiting = true
        generation += 1
        cancelLapseTimer?(); cancelLapseTimer = nil
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            enqueue {
                await self.endLease(restore: true)
                if self.readout.isOn { self.setState(.off) }
                cont.resume()
            }
        }
    }

    /// The Developer run's lease has been asked for (and granted or refused): the hold may set up again once the run is over.
    func developerDone() {
        developerWaiting = false
        evaluate()
    }

    /// Report 0x06 byte 15 bit 0x02 changed (`ControllerFrameEdges`).
    func softwareModeBit(_ on: Bool) {
        bitOn = on
        if on {
            if readout.isOn { bitSeen = true }
            return
        }
        // A lapse: only after the bit was seen set in this set-up, never during a restore, only while the hold has the lease.
        guard bitSeen, readout.state == .held, !ending, !takeover.restoreRunning, takeover.holdActive else { return }
        lapse()
    }

    /// The takeover ended the hold's lease for its own reason (a restore nobody asked the lease for).
    private func leaseEnded(tag: Int, reason: ControllerRestoreReason) {
        guard tag == leaseTag, lease != nil else { return }
        lease = nil
        leaseTag += 1
        generation += 1
        cancelLapseTimer?(); cancelLapseTimer = nil
        lastWrittenTable = nil
        barLit = nil
        Self.log.notice("hold: the lease ended (\(reason.rawValue, privacy: .public))")
        if readout.isOn { setState(.off) }
        evaluate()
    }

    // MARK: Deciding to set up

    /// Starts a set-up when everything allows it. Cheap, and called after every change that could matter.
    private func evaluate() {
        guard readout.setting, !shuttingDown, !sleeping, !developerWaiting, consoleAllowed, !ending else { return }
        guard readout.state == .off || readout.state == .paused else { return }
        guard lease == nil, control.isActive, control.channelLinked else { return }
        guard takeover.lease == nil, !takeover.restoreRunning, !takeover.state.isChanged, takeover.beginRefusal == nil else { return }
        startSetUp()
    }

    private var pauseNote: String {
        "it set up more than \(parameters.setUpLimit) times in \(Int(parameters.setUpWindow / 60)) minutes, which looks like the engine restarting in a loop"
    }

    private func startSetUp() {
        // More than `setUpLimit` set-ups within the window pause the hold; the next time the controller is on, it looks again.
        let wall = wallNow()
        let recent = store.recentSetUps(now: wall, window: parameters.setUpWindow)
        if recent.count >= parameters.setUpLimit {
            if readout.state != .paused {
                Self.log.error("hold: \(recent.count + 1) set-ups in \(Int(self.parameters.setUpWindow)) s; paused")
                setState(.paused, note: pauseNote)
            }
            return
        }
        store.recordSetUp(now: wall, window: parameters.setUpWindow)
        setUpsTotal += 1
        lastSetUpAt = now()
        bitSeen = false
        generation += 1
        let gen = generation
        setState(.settingUp)
        enqueue { await self.runSetUp(gen) }
    }

    // MARK: The set-up

    private func enqueue(_ body: @escaping @ControlActor () async -> Void) {
        activity.withLock { $0 += 1 }
        let previous = work
        work = Task { [activity] in
            await previous?.value
            await body()
            activity.withLock { $0 -= 1 }
        }
    }

    private enum Step { case ok, off, ended, refused(Int, String?) }

    private func step(_ r: ControllerOpResult) -> Step {
        if r.status == ControllerOpStatus.ok { return .ok }
        if r.status == ControllerOpStatus.notSent { return .off }
        if r.status == ControllerOpStatus.leaseEnded { return .ended }
        return .refused(r.status, r.note)
    }

    private func holdTable(from copy: [UInt8], keyTable kt: HardwareDescription.KeyTable) -> [UInt8] {
        var t = copy
        for id in parameters.tableKeys { if let byte = kt.keys[id] { t[byte] = kt.keep } }
        return t
    }

    /// The four set-up steps. Every `guard` on `gen` is a way out for an event that arrived meanwhile (it has its own way of ending).
    private func runSetUp(_ gen: Int) async {
        guard gen == generation else { return }
        guard let kt = takeover.hardware.keyTable, let lighting = takeover.hardware.lighting else {
            return await stopHold(note: "the controller's description has no key table or lights, so GDHub changed nothing", gen: gen, restore: false)
        }
        // The lease: the one that is held (a set-up again after a lapse), or a new one.
        let l: ControllerLease
        if let existing = lease, takeover.lease === existing, !existing.isEnded {
            l = existing
            l.prepareForSetUpAgain()
        } else {
            leaseTag += 1
            let tag = leaseTag
            guard let made = takeover.begin(owner: ControllerLease.holdOwner, onRestoredEarly: { [weak self] reason, _ in
                let hold = self
                ControlActor.post { hold?.leaseEnded(tag: tag, reason: reason) }
            }) else {
                Self.log.notice("hold: the guard would not begin a lease: \(self.takeover.beginRefusal ?? "?", privacy: .public)")
                setState(.off)
                return
            }
            made.grantConsent()                  // the setting is the owner's yes
            lease = made
            lastWrittenTable = nil
            barLit = nil
            l = made
        }

        // 1. the key table
        let read = await l.perform(.readKeyTable)
        guard gen == generation else { return }
        switch step(read) {
        case .off, .ended: return await abandon(gen)
        case .refused, .ok: break
        }
        guard read.status == ControllerOpStatus.ok, read.accepted == true, let table = read.table,
              let copy = l.keyTableCopy, l.keyTableCopyWasRead == true, copy.count == kt.length else {
            return await stopHold(note: "its key table could not be read (\(read.note ?? "no accepted reading")), so GDHub changed nothing",
                                  gen: gen, restore: true)
        }
        let expected = holdTable(from: copy, keyTable: kt)
        let writeNeeded: Bool
        if table == copy {
            writeNeeded = true
        } else if let own = lastWrittenTable, table == own {
            writeNeeded = false                    // after a lapse or a wake the table is still the one the hold wrote
        } else {
            return await stopHold(note: "its key table is neither the one GDHub first read nor the one it wrote, so GDHub left it alone",
                                  gen: gen, restore: true)
        }

        // 2. software mode
        let mode = await l.perform(.softwareMode)
        guard gen == generation else { return }
        switch step(mode) {
        case .ok: break
        case .off, .ended: return await abandon(gen)
        case .refused(let status, _):
            return await stopHold(note: "the controller did not accept software mode (status \(status)), so GDHub gave it back", gen: gen, restore: true)
        }

        // 3. the hold's table, then read back
        if writeNeeded {
            let write = await l.perform(.keysToController(parameters.tableKeys))
            guard gen == generation else { return }
            switch step(write) {
            case .ok: break
            case .off, .ended: return await abandon(gen)
            case .refused(let status, _):
                return await stopHold(note: "the controller did not accept the key table (status \(status)), so GDHub gave it back", gen: gen, restore: true)
            }
        }
        let back = await l.perform(.readKeyTable)
        guard gen == generation else { return }
        switch step(back) {
        case .off, .ended: return await abandon(gen)
        case .refused, .ok: break
        }
        guard back.status == ControllerOpStatus.ok, back.accepted == true, back.table == expected else {
            return await stopHold(note: "the key table did not read back as GDHub wrote it, so GDHub gave the controller back", gen: gen, restore: true)
        }
        lastWrittenTable = expected

        // 4. keep-alive, the bar colour, the colour again every few seconds
        _ = await l.perform(.heartbeat(on: true))
        guard gen == generation else { return }
        var colours = [LEDColor](repeating: LEDColor(r: 0, g: 0, b: 0), count: lighting.leds)
        let shown = bar.colour
        colours[0] = shown
        var lit = await l.perform(.lights(colours))
        if lit.status != ControllerOpStatus.ok, lit.status != ControllerOpStatus.notSent, lit.status != ControllerOpStatus.leaseEnded {
            guard gen == generation else { return }
            lit = await l.perform(.lights(colours))                   // once more: a refusal here is usually the controller being slow
        }
        guard gen == generation else { return }
        switch step(lit) {
        case .ok: break
        case .off, .ended: return await abandon(gen)
        case .refused(let status, _):
            return await stopHold(note: "the controller did not accept the bar colour (status \(status)), so GDHub gave it back", gen: gen, restore: true)
        }
        barLit = shown
        _ = await l.perform(.lightRewrite(every: parameters.lightRewriteEvery))
        guard gen == generation else { return }

        setState(.held)
        Self.log.notice("hold: held")
        // The controller lapsed while the set-up was still going: it is judged now.
        if bitSeen, !bitOn { lapse() }
    }

    /// The controller went off (or the lease was ended by the guard) during the set-up: nothing more to do; the guard's own restore
    /// and the next "on" decide what comes next.
    private func abandon(_ gen: Int) async {
        guard gen == generation else { return }
        if readout.isOn { setState(.off) }
    }

    // MARK: Lapses

    private func lapse() {
        let t = now()
        lapseTimes = lapseTimes.filter { t - $0 < parameters.lapseWindow } + [t]
        lapsesTotal += 1
        bitSeen = false
        Self.log.notice("hold: lapse \(self.lapseTimes.count)")
        if lapseTimes.count >= parameters.lapseLimit {
            generation += 1
            let gen = generation
            publish()
            enqueue {
                await self.stopHold(note: "the controller left software mode \(self.parameters.lapseLimit) times in a minute, so GDHub gave it back",
                                    gen: gen, restore: true)
            }
            return
        }
        // Set up again, at most once per `lapseSetUpEvery` seconds.
        generation += 1
        let gen = generation
        setState(.settingUp)
        let wait = max(0, (lastSetUpAt ?? -.infinity) + parameters.lapseSetUpEvery - t)
        let again: @ControlActor () -> Void = { [weak self] in
            guard let self, gen == self.generation else { return }
            self.cancelLapseTimer = nil
            self.setUpAgainAfterLapse(gen)
        }
        if wait <= 0 { again() } else { cancelLapseTimer = scheduler.after(wait, again) }
    }

    private func setUpAgainAfterLapse(_ gen: Int) {
        guard readout.setting, !shuttingDown, !sleeping, !developerWaiting, consoleAllowed, lease != nil else { return }
        let wall = wallNow()
        if store.recentSetUps(now: wall, window: parameters.setUpWindow).count >= parameters.setUpLimit {
            generation += 1
            enqueue {
                await self.endLease(restore: true)
                self.setState(.paused, note: self.pauseNote)
            }
            return
        }
        store.recordSetUp(now: wall, window: parameters.setUpWindow)
        setUpsTotal += 1
        lastSetUpAt = now()
        bitSeen = false
        generation += 1
        let g = generation
        setState(.settingUp)
        enqueue { await self.runSetUp(g) }
    }

    // MARK: Ending

    /// Gives the controller back (a converging restore) and lets the lease go. Without `restore` the lease only ends (the controller
    /// cannot be reached: another user is at the console).
    private func endLease(restore: Bool) async {
        cancelLapseTimer?(); cancelLapseTimer = nil
        guard let l = lease else { return }
        lease = nil
        leaseTag += 1
        if restore {
            ending = true
            publish()
            let r = await l.restore(reason: .requested, keepLights: parameters.giveBackKeepsLights)
            ending = false
            if !r.ok { Self.log.error("hold: the give-back was not confirmed: \(r.note, privacy: .public)") }
        }
        lastWrittenTable = nil
        barLit = nil
        l.end()
    }

    /// Gives the controller back (when `restore`) and stops with a note until the owner turns the setting off and on.
    private func stopHold(note: String, gen: Int, restore: Bool) async {
        guard gen == generation else { return }
        Self.log.error("hold: stopped: \(note, privacy: .public)")
        await endLease(restore: restore)
        guard readout.setting else { setState(.off); return }
        setState(.stopped, note: note)
    }
}
