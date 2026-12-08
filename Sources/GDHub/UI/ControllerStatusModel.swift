import Foundation
import Combine

/// What the user's actions on the controller turn into when the engine holds the control channel: commands over the link. The app
/// in engine mode has no sender and no `EnvisionProControl`; it asks. A display-only copy has none of this (`canChange` is false).
protocol ControllerRemote: AnyObject, Sendable {
    func apply(_ setting: SleepSetting)
    func giveBack()
    func refreshProfileSoon()
    /// "Let GDHub run the controller": on or off.
    func setHold(_ on: Bool)
    /// The profile chip's menu and "Edit mapping": switch to this profile now (the engine writes only its state file).
    func selectProfile(id: String)
}

extension ControllerRemote {
    func setHold(_ on: Bool) {}
    func selectProfile(id: String) {}
}

/// What the screens read of the controller: battery, sleep setting, active profile slot, busy, the last error, whether the
/// sleep control is hidden and whether the menu offers to give the controller back. A main-actor copy with three possible sources
/// (controller-in-engine-plan, C1 and C3):
/// - **in-app mode**: fed from a local `EnvisionProControl` and `ControllerTakeover` (both run on `ControlActor` and hold nothing a
///   view could observe), and the user's actions go into them, posted in the order they were made;
/// - **engine mode**: fed from the engine's status (`receive(_ readout:)`, from the link's events and the status file), and the
///   user's actions go over the link (`remote`);
/// - **display-only copy**: fed from the status file; it changes nothing (`canChange` is false).
@MainActor
final class ControllerStatusModel: ObservableObject {
    @Published private(set) var batteryPercent: Double?
    @Published private(set) var sleepSetting: SleepSetting?
    /// Set on every reading of the slot, also one that repeats the value: Developer mode is told each reading
    /// (`EnvisionProDevice.noteProfileSlot`).
    @Published private(set) var profileSlot: Int?
    @Published private(set) var isBusy = false
    @Published private(set) var lastError: String?
    /// True while the controller is changed (by this copy, or by another running copy): the sleep setting is hidden everywhere.
    @Published private(set) var sleepControlHidden = false
    /// The Controller menu shows "Give the controller back its own settings".
    @Published private(set) var showsGiveBack = false
    /// This copy of the app (in engine mode: its engine) changed the controller and has not given it back yet.
    @Published private(set) var isChanged = false
    /// Another running copy of the app holds the controller changed.
    @Published private(set) var externallyChanged = false
    /// This copy may change the controller (a local control, or the link to the engine); false in a display-only copy.
    @Published private(set) var canChange: Bool
    /// The engine's controller-hold: the setting, its state and note, and the bar colour it shows while it holds (docs/plans/
    /// app-profiles-plan.md, P2). Empty in in-app mode, where there is no hold.
    @Published private(set) var hold = HoldReadout()
    /// The engine's active profile (docs/plans/app-profiles-plan.md, P4): id, name and colour. nil in in-app mode and before the engine says.
    @Published private(set) var profile: ProfileReadout?
    /// The app the engine sees in front (bundle id and name): no view shows it yet. nil in in-app mode and before the engine says.
    @Published private(set) var frontApp: FrontAppReadout?
    /// Keys and mouse (docs/plans/app-profiles-plan.md, "K"): some control sends a key or a mouse button (`keysNeeded`), and whether macOS lets the
    /// engine post them (`keysAllowed`, Accessibility). false in in-app mode and before the engine says. Developer mode's row 24 reads `keysAllowed`.
    @Published private(set) var keysNeeded = false
    @Published private(set) var keysAllowed = false
    /// How the engine sends keys and mouse (`KeysPath`), and the state of the driver's keyboard and mouse (the Developer-only Driver menu shows
    /// them). nil / off in in-app mode and before the engine says; nil also for an older engine's file.
    @Published private(set) var keysPath: KeysPath?
    @Published private(set) var keyboardDevice = KeyDeviceState.off
    @Published private(set) var mouseDevice = KeyDeviceState.off
    /// Some control sends keys or the mouse, macOS has not been told GDHub may, and the keys go through that permission: the status strip says so,
    /// with a button for the right page. Never on the driver path (`driver`, `waitingForDriver`): the driver's devices need no permission.
    var needsKeysPermission: Bool { keysNeeded && !keysAllowed && (keysPath?.needsPermission ?? true) }
    /// The Controller menu shows "Let GDHub run the controller": only where the engine holds the controller and this copy may change it
    /// (hidden in in-app and display-only modes).
    var holdSettingAvailable: Bool { remote != nil && control == nil && canChange }

    /// What the device's lights are, for the views that paint them.
    let lights: LightsDescription
    private var control: EnvisionProControl?
    private var takeover: ControllerTakeover?
    private var remote: ControllerRemote?
    private var profileReadings = 0

    /// In-app mode: a local control (and takeover).
    init(control: EnvisionProControl, takeover: ControllerTakeover? = nil) {
        lights = control.lights
        canChange = true
        attachLocal(control: control, takeover: takeover)
    }

    /// Engine mode (`remote` set) and display-only (`remote` nil): nothing local; the status comes in through `receive(_:)`.
    init(lights: LightsDescription = .bundled, remote: ControllerRemote? = nil) {
        self.lights = lights
        self.remote = remote
        canChange = remote != nil
    }

    /// Builds the model's ties to a local control: its status feeds the model, and the user's actions go into it. Also used when an
    /// engine session falls back to in-app mode (the engine is out; this process holds the channel from now on).
    func attachLocal(control: EnvisionProControl, takeover: ControllerTakeover? = nil) {
        self.control = control
        self.takeover = takeover
        remote = nil
        canChange = true
        receive(EngineControllerReadout())                   // what the engine last said no longer holds
        // Called on the control's actor; the copy is made on the main actor, in the order the changes happened.
        control.statusSink = { [weak self] status in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(status) } }
        }
        if let takeover {
            takeover.statusSink = { [weak self] status in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(status) } }
            }
            // The takeover may have found something (a file of another copy) before the sink was set: ask once.
            ControlActor.post { takeover.publishStatus() }
        }
    }

    func receive(_ s: ControlStatus) {
        if batteryPercent != s.batteryPercent { batteryPercent = s.batteryPercent }
        if sleepSetting != s.sleepSetting { sleepSetting = s.sleepSetting }
        if profileReadings != s.profileReadings {
            profileReadings = s.profileReadings
            profileSlot = s.profileSlot
        }
        if isBusy != s.isBusy { isBusy = s.isBusy }
        if lastError != s.lastError { lastError = s.lastError }
    }

    func receive(_ s: TakeoverStatus) {
        if isChanged != s.isChanged { isChanged = s.isChanged }
        if externallyChanged != s.externallyChanged { externallyChanged = s.externallyChanged }
        if showsGiveBack != s.showsGiveBack { showsGiveBack = s.showsGiveBack }
        setSleepControlHidden(s.sleepControlHidden)
    }

    /// What the engine says (the link's event, the status file): both halves at once. A repeated slot reading counts: the reading
    /// counter moved, so `profileSlot` is set again.
    func receive(_ r: EngineControllerReadout) {
        var control = ControlStatus()
        control.batteryPercent = r.batteryPercent
        control.sleepSetting = r.sleepSetting
        control.profileSlot = r.profileSlot
        control.profileReadings = r.profileReadings
        control.isBusy = r.isBusy
        control.lastError = r.lastError
        receive(control)
        receive(TakeoverStatus(isChanged: r.isChanged, externallyChanged: r.externallyChanged, showsGiveBack: r.showsGiveBack,
                               sleepControlHidden: r.sleepControlHidden))
        if hold != r.hold { hold = r.hold }
        if profile != r.profile { profile = r.profile }
        if frontApp != r.frontApp { frontApp = r.frontApp }
    }

    /// What the engine says of keys and mouse: needed by the mapping in force, and allowed by macOS.
    func receive(keysNeeded needed: Bool, allowed: Bool, path: KeysPath? = nil, keyboard: KeyDeviceState = .off, mouse: KeyDeviceState = .off) {
        if keysNeeded != needed { keysNeeded = needed }
        if keysAllowed != allowed { keysAllowed = allowed }
        if keysPath != path { keysPath = path }
        if keyboardDevice != keyboard { keyboardDevice = keyboard }
        if mouseDevice != mouse { mouseDevice = mouse }
    }

    func setSleepControlHidden(_ hidden: Bool) {
        if sleepControlHidden != hidden { sleepControlHidden = hidden }
    }

    /// A command to the engine did not go through (the link is down, the engine refused): shown until the engine's next status.
    func noteCommandFailure(_ text: String) {
        lastError = text
    }

    // MARK: The user's actions

    /// Applies a sleep preset (the control checks its gate and does nothing while the controller is changed).
    func apply(_ setting: SleepSetting) {
        if let control {
            ControlActor.post { control.apply(setting) }
        } else {
            remote?.apply(setting)
        }
    }

    /// A Profile press just ended: the control reads the slot soon.
    func refreshProfileSoon() {
        if let control {
            ControlActor.post { control.refreshProfileSoon() }
        } else {
            remote?.refreshProfileSoon()
        }
    }

    /// The menu's "Let GDHub run the controller" (engine mode only: the engine stores the setting and does the work).
    func setHold(_ on: Bool) {
        guard holdSettingAvailable else { return }
        remote?.setHold(on)
    }

    /// The profile chip's menu, "Edit mapping" and a deleted profile's replacement: asks the engine to switch to profile `id` now. Engine mode only
    /// (the app follows what the engine says; it never decides which profile is active).
    func selectProfile(id: String) {
        guard holdSettingAvailable else { return }
        remote?.selectProfile(id: id)
    }

    /// The menu's "Give the controller back its own settings".
    func giveBack() {
        if let takeover {
            ControlActor.post { takeover.giveBack() }
        } else {
            remote?.giveBack()
        }
    }
}

/// Keeps the model true from what the engine says, whichever way it says it (controller-in-engine-plan, C3a, item 3): the link's
/// events (prompt), the read at connect, and the status file (a display-only copy's only source, and the safety net for a lost
/// event). Every report carries the time the engine built it, and the newest wins, so the order the sources deliver in does not
/// matter. A report of another engine instance wins regardless (its clock is a new one). A status nobody has renewed for
/// `staleAfter` seconds (the engine writes every 30 s, even when nothing changed) is dropped: the model shows "unknown".
@MainActor
final class EngineControllerFeed {
    static let staleAfter: TimeInterval = 100
    private let model: ControllerStatusModel
    private let now: () -> Double
    private var newest: Double = 0
    private var instance = ""
    private var showing = false
    /// Every controller the engine reads for the pad, as its report says them (empty when it says none, or when its report went stale).
    var onDevices: (([EngineDeviceStatus]) -> Void)?

    init(model: ControllerStatusModel, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.model = model
        self.now = now
    }

    /// A report from any source; nil (no file) is no news.
    func receive(_ report: EngineControllerStatus?) {
        guard let r = report else { return }
        guard r.instanceID != instance || r.updatedAt >= newest else { return }
        instance = r.instanceID
        newest = r.updatedAt
        // Too old to trust: the engine stopped writing, or it is an old file of a dead one.
        guard now() - r.updatedAt <= Self.staleAfter else { return clear() }
        showing = true
        PadIdentityFollow.shared.engineSays(id: r.padIdentity, note: r.padNote)      // the pad the engine publishes, for the Developer reader
        model.receive(r.controller)
        model.receive(keysNeeded: r.keysNeeded, allowed: r.keysAllowed, path: r.keysPath, keyboard: r.keyboardDevice, mouse: r.mouseDevice)
        onDevices?(r.devices ?? [])
    }

    /// Re-judges the last report against the clock (nothing arrives when the engine is gone).
    func tick() {
        guard showing, now() - newest > Self.staleAfter else { return }
        clear()
    }

    private func clear() {
        showing = false
        PadIdentityFollow.shared.engineGone()
        model.receive(EngineControllerReadout())
        model.receive(keysNeeded: false, allowed: false)
        onDevices?([])
    }
}
