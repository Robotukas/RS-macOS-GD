import Foundation
import os

/// `EngineTransport` over `NSXPCConnection` to the engine's Mach service. The thin part of the link: everything with a rule in
/// it is in `EngineLink`. Not testable without the engine running as a launchd job (see `EngineXPCListener`).
final class XPCEngineTransport: NSObject, EngineTransport, EngineClientXPC, @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    private let machService: String
    private let requirement: PeerRequirement.Outcome
    private var connection: NSXPCConnection?
    var onEvent: ((Data) -> Void)?
    var onInterrupted: (() -> Void)?
    var onInvalidated: (() -> Void)?

    init(machService: String = EngineIPC.machService, requirement: PeerRequirement.Outcome = PeerRequirement.forSelf()) {
        self.machService = machService
        self.requirement = requirement
    }

    func resume() {
        let c = NSXPCConnection(machServiceName: machService, options: [])
        c.remoteObjectInterface = NSXPCInterface(with: EngineXPC.self)
        c.exportedInterface = NSXPCInterface(with: EngineClientXPC.self)
        c.exportedObject = self
        // The engine must be the signed program of this team (the engine checks the app the same way).
        switch requirement {
        case .requirement(let text): c.setCodeSigningRequirement(text)
        case .skipped(let why): Self.log.error("link: connecting WITHOUT a signing requirement: \(why, privacy: .public)")
        }
        c.interruptionHandler = { [weak self] in self?.onInterrupted?() }
        c.invalidationHandler = { [weak self] in self?.onInvalidated?() }
        connection = c
        c.resume()
    }

    func send(_ payload: Data, reply: @escaping (Data?) -> Void) {
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ _ in reply(nil) }) as? EngineXPC else { return reply(nil) }
        proxy.request(payload) { reply($0) }
    }

    func invalidate() {
        connection?.invalidationHandler = nil
        connection?.interruptionHandler = nil
        connection?.invalidate()
        connection = nil
    }

    // MARK: EngineClientXPC

    func event(_ payload: Data) { onEvent?(payload) }
}
