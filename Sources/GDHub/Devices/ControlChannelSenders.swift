import Foundation

/// What may be built to send to a controller (docs/plans/omega-plan.md §5, "No sender exists for a device without a control channel").
/// The control's background traffic (the battery, sleep and profile reads on "active" and every 60 s) uses the Envision's fixed target, so for
/// a device whose description has no control channel nothing that could send is built at all: no `EnvisionProControl`, no
/// `ControlInterfaceLink`, no `EngineControllerHost`, no `InterfaceFourReader`, and `HIDMonitor.sendOutputReport` refuses its devices.
/// Safety rule 1: GDHub sends nothing to the Omega or its receiver.
enum ControlChannelSenders {
    /// The things that can put a report on a controller.
    enum Sink: String, CaseIterable, Sendable {
        case envisionProControl, controlInterfaceLink, engineControllerHost, interfaceFourReader, hidMonitorOutput
    }

    /// The senders `description` may have: all of them with a control channel, none without.
    static func sinks(for description: DeviceDescription) -> [Sink] {
        description.hasControlChannel ? Sink.allCases : []
    }

    /// May an output report go to a device that shows `vendorId`/`productId` and has (or has not) the vendor control usage page? Only when the
    /// description that owns the identity has a control channel and the interface itself carries the control page.
    static func maySend(vendorId: Int, productId: Int, hasControlPage: Bool, descriptions: [DeviceDescription] = DeviceRegistry.all) -> Bool {
        guard hasControlPage else { return false }
        guard let d = descriptions.first(where: { $0.identities.contains { $0.vendorId == vendorId && $0.productId == productId } }) else { return false }
        return d.hasControlChannel
    }
}
