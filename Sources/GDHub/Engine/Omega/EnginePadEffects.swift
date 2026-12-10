import Foundation
import os

/// What `PadArbiter` does to the engine, in the order it calls it (docs/plans/omega-plan.md §4): the router and the poster let go, the pad
/// goes neutral, the echo state is reset, the new driver's mapping is set, the core is told its status, the driver is told the mapping
/// changed. Everything here is on `vhidQueue`. With only the Envision registered the arbiter calls just two of these, and they are what
/// `presence.onChange` did before there was an arbiter: `releaseHeldOutputs` and `controllerStatus`.
final class EnginePadEffects: PadArbiterEffects {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    private let router: OutputRouter
    private let poster: OutputPosting
    private let core: EngineCore
    private let supervisor: TapSupervisor
    /// The mapping a device runs (the Envision's composed one, or a device's factory one).
    var mappingFor: (String) -> ControlMapping = { _ in .default }
    /// A change of driver, after the arbiter's own bookkeeping (the engine's status, the devices' state).
    var onDriverChanged: ((String?, String?) -> Void)?

    init(router: OutputRouter, poster: OutputPosting, core: EngineCore, supervisor: TapSupervisor) {
        self.router = router
        self.poster = poster
        self.core = core
        self.supervisor = supervisor
    }

    func releaseHeldOutputs() {
        router.reset()
        poster.releaseAll(.controllerGone, wait: false)          // K: a key is not held by a controller that is gone
    }

    func padNeutral() { core.sink.neutral(force: false) }       // LIVE: the neutral is the driver's own, inside the stand-down

    func resetEchoState() { core.sink.resetEchoState() }

    /// Called with the device whose mapping is about to be the router's, before it is (O7m: the own keys are typed for the Omega's mapping only).
    var onMappingDevice: ((String) -> Void)?

    func setMapping(forDevice id: String) {
        onMappingDevice?(id)
        core.setMapping(mappingFor(id))
        router.setMapping(core.mapping)                           // lets go of what the old mapping held
    }

    func controllerStatus(_ status: ControllerStatus) { core.controllerStatus(status) }

    func invalidateMapping() { supervisor.invalidateMapping() }

    func driverChanged(from: String?, to: String?) {
        Self.log.notice("pad driven by: \(to ?? "nobody", privacy: .public) (was \(from ?? "nobody", privacy: .public))")
        onDriverChanged?(from, to)
    }
}
