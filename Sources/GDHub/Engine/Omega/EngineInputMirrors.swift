import Foundation
import os

/// The engine's end of the input mirror's subscription (`EngineCommand.subscribeInput`, docs/plans/omega-plan.md V3-Q5, O3c). It is a read: no
/// controller operation, no consent, nothing of the takeover or the hold, and it is answered for any peer. A subscription belongs to the
/// connection that asked: `unsubscribeInput` ends it, and so does the connection (`ConnectionScopedState`), so the engine never sends to, or
/// keeps its pad hook for, a client that is gone.
final class EngineInputMirrors: InputMirrorServing, @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    private let queue: DispatchQueue
    private let targets: [String: InputMirror]

    /// - Parameter queue: the engine's `vhidQueue`, where the pads and their mirrors live.
    init(queue: DispatchQueue, targets: [String: InputMirror]) {
        self.queue = queue
        self.targets = targets
    }

    static func scopeKey(device: String) -> String { "inputMirror.\(device)" }

    func subscribe(device: String, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        guard let mirror = targets[device] else { return reply(.failure("the engine does not read \(device)")) }
        let key = Self.scopeKey(device: device)
        guard !context.scope.holds(key) else { return reply(EngineReply(ok: true)) }         // this connection is subscribed already
        let token = UUID().uuidString
        let push = context.push
        // Added first, and only then registered with the connection: a connection that ended meanwhile runs its release at once, and that
        // removal is queued behind this addition.
        queue.async {
            mirror.add(token: token) { entries in push(.inputChanges(device: device, entries: entries)) }
            Self.log.notice("input mirror: \(device, privacy: .public) subscribed (\(mirror.subscriberCount) now)")
            reply(EngineReply(ok: true))
        }
        context.scope.hold(key) { [queue] in
            queue.async {
                mirror.remove(token: token)
                Self.log.notice("input mirror: \(device, privacy: .public) subscription ended with its connection (\(mirror.subscriberCount) left)")
            }
        }
    }

    func unsubscribe(device: String, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        guard targets[device] != nil else { return reply(.failure("the engine does not read \(device)")) }
        let key = Self.scopeKey(device: device)
        guard context.scope.holds(key) else { return reply(EngineReply(ok: true)) }          // nothing was subscribed by this connection
        // Running the release removes the subscriber; dropping the key first would forget it without that.
        context.scope.release(key)
        queue.async { reply(EngineReply(ok: true)) }
    }
}
