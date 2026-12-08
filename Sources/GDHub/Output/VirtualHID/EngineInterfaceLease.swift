import Foundation
import os

/// The app's end of a listening row's read-only interface lease (docs/plans/omega-plan.md V3.3). The engine reads a controller's Xbox-protocol
/// interface itself to drive the game pad, and an interface takes one opener, so a listening row that opens it (the template's
/// `usbInterfaces`) first asks the engine to let go of it, and gives it back when the row is over.
///
/// Two requests on the engine link: `releaseInterface` (answered after the engine's reader has destroyed the interface) and
/// `takeInterfaceBack`. It is not the controller lease: it carries no controller operation and no consent, and it has nothing to do with the
/// takeover or the hold. The engine ends it by itself when this connection ends.
protocol DevInterfaceLeasing: AnyObject, Sendable {
    /// Asks the engine to let go of interface `interface` of device `device`. nil: it has (the row may open it now); else the reason in words.
    func release(device: String, interface: Int) async -> String?
    /// The row is over. Fire and forget: the engine opens the interface again under its retry rule.
    func takeBack(device: String, interface: Int)
}

final class EngineInterfaceLease: DevInterfaceLeasing, @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    private let link: EngineLink

    init(link: EngineLink) { self.link = link }

    func release(device: String, interface: Int) async -> String? {
        let reply = await link.request(.releaseInterface(device: device, interface: interface))
        if reply.ok { return nil }
        let why = reply.error ?? "no answer"
        Self.log.notice("link: interface not let go: \(why, privacy: .public)")
        return why
    }

    func takeBack(device: String, interface: Int) {
        link.send(.takeInterfaceBack(device: device, interface: interface)) { reply in
            if !reply.ok { Self.log.notice("link: interface not taken back: \(reply.error ?? "?", privacy: .public)") }
        }
    }
}
