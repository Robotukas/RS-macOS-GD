import Foundation
import os

/// How a page asks the engine for a controller's input (docs/plans/omega-plan.md V3-Q5, O3c): a subscription on the engine link, for a game pad only
/// the engine can read. The events come back through the link's `onEvent` (`EngineEvent.inputChanges`), which the app routes to the page.
protocol InputMirrorSubscribing: AnyObject, Sendable {
    /// Asks the engine to send `device`'s input. `completion(true)` once the engine has the subscription in place (any thread), false with the
    /// engine saying no (an older engine, a device it does not read, the link down).
    func subscribe(device: String, completion: @escaping @Sendable (Bool) -> Void)
    /// Ends it. Fire and forget: the engine also ends it with the connection.
    func unsubscribe(device: String)
}

final class EngineInputMirrorClient: InputMirrorSubscribing, @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    private let link: EngineLink

    init(link: EngineLink) { self.link = link }

    func subscribe(device: String, completion: @escaping @Sendable (Bool) -> Void) {
        link.send(.subscribeInput(device: device)) { reply in
            if !reply.ok { Self.log.notice("link: input mirror of \(device, privacy: .public) refused: \(reply.error ?? "no answer", privacy: .public)") }
            completion(reply.ok)
        }
    }

    func unsubscribe(device: String) {
        link.send(.unsubscribeInput(device: device)) { _ in }
    }
}
