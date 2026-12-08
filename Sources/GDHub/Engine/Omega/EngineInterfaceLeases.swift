import Foundation
import os

/// The engine's end of a listening row's read-only interface lease (docs/plans/omega-plan.md V3.3). A listening row opens a device's
/// Xbox-protocol interface itself (the app's tap), and an interface takes one opener, so the row asks the engine to let go of it first:
/// `releaseInterface`. The engine answers only after its reader's `destroy()` has returned, the row starts its tap after the answer, and
/// `takeInterfaceBack` (Stop, the run's end, Back past the first step) or the end of the connection hands it back: the reader then opens it
/// again under its retry rule.
///
/// This is not the controller lease: no controller operation, no consent, and nothing of the takeover or the hold (this file does not name
/// them). The pad goes neutral through the arbiter for the lease's length because the reader's close takes the device's presence away.
final class EngineInterfaceLeases: InterfaceLeasing, @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    /// One device the engine reads, as a lease sees it: its reader and what it needs to say yes.
    struct Target {
        let reader: XInputInterfaceReader
    }

    private let queue: DispatchQueue
    private let targets: [String: Target]

    /// - Parameter queue: the engine's `vhidQueue`, where the readers live.
    init(queue: DispatchQueue, targets: [String: Target]) {
        self.queue = queue
        self.targets = targets
    }

    static func scopeKey(device: String, interface: Int) -> String { "interfaceLease.\(device).\(interface)" }

    func releaseInterface(device: String, interface: Int, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        guard let target = targets[device] else { return reply(.failure("the engine does not read \(device)")) }
        let key = Self.scopeKey(device: device, interface: interface)
        guard !context.scope.holds(key) else { return reply(EngineReply(ok: true)) }       // this connection has it already
        let reader = target.reader
        queue.async {
            guard reader.canLease(interface: interface) else { return reply(.failure("the engine does not read interface \(interface) of \(device)")) }
            // Registered first: a connection that ends before the answer still gives the interface back.
            context.scope.hold(key) { self.giveBack(reader: reader, device: device, interface: interface) }
            reader.lease {
                Self.log.notice("interface lease: \(device, privacy: .public) interface \(interface) let go for a listening row")
                reply(EngineReply(ok: true))
            }
        }
    }

    func takeInterfaceBack(device: String, interface: Int, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        guard let target = targets[device] else { return reply(.failure("the engine does not read \(device)")) }
        let key = Self.scopeKey(device: device, interface: interface)
        guard context.scope.holds(key) else { return reply(EngineReply(ok: true)) }        // nothing was let go by this connection
        context.scope.drop(key)
        giveBack(reader: target.reader, device: device, interface: interface)
        reply(EngineReply(ok: true))
    }

    private func giveBack(reader: XInputInterfaceReader, device: String, interface: Int) {
        queue.async {
            Self.log.notice("interface lease: \(device, privacy: .public) interface \(interface) taken back")
            reader.takeBack()
        }
    }
}
