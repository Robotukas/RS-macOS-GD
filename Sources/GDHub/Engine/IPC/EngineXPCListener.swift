import Foundation
import os

/// The engine's NSXPC listener on the Mach service the plist declares. The glue only: it checks the peer, resolves its
/// executable, opens a session on the host and forwards messages. NSXPC delivers on its own queues, and the router hops to its
/// serial queue at once, so nothing here runs on `vhidQueue` or the main thread (the engine has no main run loop).
///
/// Not testable without a live Mach service (SwiftPM runs have none); the logic it feeds is tested through `EngineLinkHost`.
final class EngineXPCListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    private let host: EngineLinkHost
    private let requirement: PeerRequirement.Outcome
    private let machService: String
    private var listener: NSXPCListener?

    init(host: EngineLinkHost, machService: String = EngineIPC.machService, requirement: PeerRequirement.Outcome = PeerRequirement.forSelf()) {
        self.host = host
        self.machService = machService
        self.requirement = requirement
    }

    /// Starts listening. Call once.
    func start() {
        let l = NSXPCListener(machServiceName: machService)
        l.delegate = self
        switch requirement {
        case .requirement(let text):
            l.setConnectionCodeSigningRequirement(text)
            Self.log.notice("link: listening on \(self.machService, privacy: .public), peers must satisfy: \(text, privacy: .public)")
        case .skipped(let why):
            Self.log.error("link: listening on \(self.machService, privacy: .public) WITHOUT a signing requirement: \(why, privacy: .public)")
        }
        l.resume()
        listener = l
    }

    func stop() {
        listener?.invalidate()
        listener = nil
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let peer = EnginePeer.resolve(pid: connection.processIdentifier)
        connection.exportedInterface = NSXPCInterface(with: EngineXPC.self)
        connection.remoteObjectInterface = NSXPCInterface(with: EngineClientXPC.self)
        let session = host.openSession(peer: peer) { [weak connection] data in
            guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ error in
                Self.log.error("link: event not delivered: \(String(describing: error), privacy: .public)")
            }) as? EngineClientXPC else { return }
            proxy.event(data)
        }
        connection.exportedObject = ExportedEngine(session: session)
        // The app quitting or crashing ends the connection: whatever it held is released (see `ConnectionScopedState`).
        connection.invalidationHandler = { session.close() }
        connection.interruptionHandler = { session.close() }
        Self.log.notice("link: connection from pid \(peer.pid) \(peer.executablePath ?? "?", privacy: .public) (may change the controller: \(session.router.mayChangeController))")
        connection.resume()
        return true
    }
}

/// The object a connection exports.
private final class ExportedEngine: NSObject, EngineXPC {
    private let session: EngineLinkSession
    init(session: EngineLinkSession) { self.session = session }

    func request(_ payload: Data, reply: @escaping (Data) -> Void) {
        session.receive(payload, reply: reply)
    }
}
