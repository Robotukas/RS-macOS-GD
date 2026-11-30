import Foundation
import Combine

/// What the screens read of the controller: battery, sleep setting, active profile slot, busy, the last error, whether the
/// sleep control is hidden and whether the menu offers to give the controller back. A main-actor copy, fed from
/// `EnvisionProControl` and `ControllerTakeover` (both run on `ControlActor` and hold nothing a view could observe). The user's
/// actions go the other way: into the control and the takeover, on their actor, posted in the order they were made.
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
    /// This copy of the app changed the controller and has not given it back yet.
    @Published private(set) var isChanged = false
    /// Another running copy of the app holds the controller changed.
    @Published private(set) var externallyChanged = false

    /// What the device's lights are, for the views that paint them.
    let lights: LightsDescription
    private let control: EnvisionProControl
    private let takeover: ControllerTakeover?
    private var profileReadings = 0

    init(control: EnvisionProControl, takeover: ControllerTakeover? = nil) {
        self.control = control
        self.takeover = takeover
        lights = control.lights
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

    func setSleepControlHidden(_ hidden: Bool) {
        if sleepControlHidden != hidden { sleepControlHidden = hidden }
    }

    // MARK: The user's actions

    /// Applies a sleep preset (the control checks its gate and does nothing while the controller is changed).
    func apply(_ setting: SleepSetting) {
        let control = control
        ControlActor.post { control.apply(setting) }
    }

    /// A Profile press just ended: the control reads the slot soon.
    func refreshProfileSoon() {
        let control = control
        ControlActor.post { control.refreshProfileSoon() }
    }

    /// The menu's "Give the controller back its own settings".
    func giveBack() {
        guard let takeover else { return }
        ControlActor.post { takeover.giveBack() }
    }
}
