import Foundation
import Combine

/// What the screens read of the controller: battery, sleep setting, active profile slot, busy, the last error, and whether the
/// sleep control is hidden. A main-actor copy, fed from `EnvisionProControl` (which runs on `ControlActor` and holds nothing a
/// view could observe) and from the takeover (which decides `sleepControlHidden`). The user's actions go the other way: into
/// the control, on its actor.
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

    /// What the device's lights are, for the views that paint them.
    let lights: LightsDescription
    private let control: EnvisionProControl
    private var profileReadings = 0

    init(control: EnvisionProControl) {
        self.control = control
        lights = control.lights
        // Called on the control's actor; the copy is made on the main actor, in the order the changes happened.
        control.statusSink = { [weak self] status in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(status) } }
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

    func setSleepControlHidden(_ hidden: Bool) {
        if sleepControlHidden != hidden { sleepControlHidden = hidden }
    }

    // MARK: The user's actions

    /// Applies a sleep preset (the control checks its gate and does nothing while the controller is changed).
    func apply(_ setting: SleepSetting) {
        let control = control
        Task { await control.apply(setting) }
    }

    /// A Profile press just ended: the control reads the slot soon.
    func refreshProfileSoon() {
        let control = control
        Task { await control.refreshProfileSoon() }
    }
}
