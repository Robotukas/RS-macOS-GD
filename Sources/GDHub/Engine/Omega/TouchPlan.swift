import Foundation

/// What the active profile makes of a controller's touchpad, as the pad reads it (docs/plans/omega-plan.md, O7d): the touch settings, and which of the
/// pad's halves have a pick of their own in the profile (such a half does its pick in every mode; a half without one is the trackpad's click in
/// Trackpad mode). Made from the composed mapping; the engine hands it to the pad (`OmegaPad.setTouchPlan`) whenever that changes.
struct TouchPlan: Equatable, Sendable {
    var settings: TouchSettings
    /// For each half of the pad, in the layout's order: the profile gives it a pick.
    var pickedHalves: [Bool]

    /// O7c's behaviour (the fingers and the click go to the pad): what the pad does until the engine has said anything.
    static let playstation = TouchPlan(settings: TouchSettings(mode: .playstation), pickedHalves: [])

    init(settings: TouchSettings, pickedHalves: [Bool]) {
        self.settings = settings
        self.pickedHalves = pickedHalves
    }

    /// - Parameter halves: the control ids of the pad's halves, left to right (`DeviceDescription.touchControls`).
    init(mapping: ControlMapping, halves: [String]) {
        self.init(settings: mapping.touch ?? .standard, pickedHalves: halves.map { mapping.outputs[$0] != nil })
    }

    func picked(_ half: Int) -> Bool { half >= 0 && half < pickedHalves.count && pickedHalves[half] }
}
