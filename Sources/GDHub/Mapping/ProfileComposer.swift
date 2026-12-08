import Foundation

/// The one place the mapping a process drives is put together (docs/plans/app-profiles-plan.md, "P4: the profiles and the composer"):
/// the shared learned bindings from the mapping file (`buttons`, `sticks`, `physicalBits`) with the active profile's `outputs`, and, while
/// the controller-hold is engaged, the paddles and SAX keys composed into what their echo would have sent (`ControlMapping.composedForHold`).
/// The engine drives `composed(holdEngaged:)`; the app shows and edits `composed()`, and a switch of profile writes no file.
struct ProfileComposer: Equatable, Sendable {
    /// The mapping file as it is: the learned bindings are what count; its own `outputs` are kept as they were (the migration's source) and
    /// are not used once there is a profile.
    var shared: ControlMapping
    var profiles: ProfilesFile
    /// The active profile's id. One that names no profile (it was deleted) means the default profile.
    var activeID: String?
    /// The controls that have a frame button of their own (a learned key, `LearnedKeyPlan.ownButtons`) and the control ids beyond the Envision's
    /// lists a profile may map (`DeviceDescription.learnableExtraControls`): both belong to the controller, not to a profile, so every composition
    /// carries them (docs/plans/omega-plan.md, O7b). Empty for the Envision.
    var ownButtons: [String: Int]
    var extraControls: [String]
    /// What each control with a pad output of its own sends until mapped (the touchpad's halves, O7c): also the controller's, not a profile's.
    var ownDefaults: [String: ControlOutput]

    init(shared: ControlMapping, profiles: ProfilesFile, activeID: String? = nil, ownButtons: [String: Int] = [:], extraControls: [String] = [],
         ownDefaults: [String: ControlOutput] = [:]) {
        self.shared = shared
        self.profiles = profiles
        self.activeID = activeID
        self.ownButtons = ownButtons
        self.extraControls = extraControls
        self.ownDefaults = ownDefaults
    }

    /// The profile in force.
    var active: Profile { profiles.active(id: activeID) }

    /// The id of `active`: what the state file and the status carry, so they never name a profile that is gone.
    var resolvedActiveID: String { active.id }

    /// The shared bindings with the active profile's outputs. With only "Default", made by the migration from the mapping file, this is the
    /// mapping file's own mapping, exactly.
    func composed() -> ControlMapping {
        var m = Self.compose(shared: shared, profile: active)
        m.ownButtons = ownButtons
        m.extraControlIDs = extraControls
        m.ownDefaults = ownDefaults
        // A controller with a touchpad (its halves have a pad output of their own): the profile's touch settings (O7d). The Envision has none.
        m.touch = ownDefaults.isEmpty ? nil : active.touchSettings
        // The Button Shifter layers (O7e): what the profile holds (only another controller's profile holds any; the Envision's composes none).
        m.layers = active.layers
        // The TrackPad Shifters' zones (O7f): what the profile holds (only another controller's profile holds any).
        m.zones = active.zones
        return m
    }

    /// `composed()`, and while the hold is engaged the paddle and SAX keys on "Controller's profile" composed as well.
    func composed(holdEngaged: Bool) -> ControlMapping {
        Self.forHold(composed(), holdEngaged: holdEngaged)
    }

    static func compose(shared: ControlMapping, profile: Profile) -> ControlMapping {
        var m = shared
        m.outputs = profile.outputs
        return m
    }

    /// What the engine drives while the hold is engaged: the mapping with the paddle and SAX keys left on "Controller's profile" composed into
    /// what their echo would have sent (the driver's GDHM v1 refuses that, so the engine's Swift mapper drives the pad); the mapping itself
    /// when it is not. One function so a test can say it.
    static func forHold(_ mapping: ControlMapping, holdEngaged: Bool) -> ControlMapping {
        holdEngaged ? mapping.composedForHold() : mapping
    }

    /// The mapping file's content after an edit made to a composed mapping: the learned bindings of `edited` go in; its `outputs` do not (they
    /// belong to the profile), so the file keeps the outputs it has.
    static func shared(applying edited: ControlMapping, to shared: ControlMapping) -> ControlMapping {
        var m = shared
        m.buttons = edited.buttons
        m.sticks = edited.sticks
        m.physicalBits = edited.physicalBits
        return m
    }
}
