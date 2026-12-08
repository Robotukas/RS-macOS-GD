import Foundation
import os

/// The engine's end of a PlayStation pad trial (`EngineCommand.padTrial`, docs/plans/ps-pad-identity-plan.md, D4).
///
/// - A trial's publish is never saved (`EngineCore.publishTrial`): `vhid.pad.identity` and `vhid.pad.enabled` are not written, so an engine that
///   crashes and restarts publishes the stored identity again.
/// - The first publish notes what was published before (an identity, or no pad) and registers its undoing on the connection's scope: when the
///   connection ends, or `identity: nil` is sent, that state is put back.
/// - The pattern runs only once the pad is published, never with Guide; `guideOnce` presses Guide once.
///
/// Everything runs on the core's queue (`vhidQueue`). The command is answered when the pad is up (or after `settleLimit`).
final class PadTrialController: PadTrialing, @unchecked Sendable {
    static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    static let scopeKey = "padTrial"
    /// The longest an answer waits for the pad to be up.
    static let settleLimit: UInt64 = 5_000_000_000

    private struct Before {
        var identity: PadIdentity?          // nil: no pad was wanted
        var heldOff: Bool                   // the auto-publish hold-off at the start
    }

    private let core: EngineCore
    private let scheduler: SinkScheduler
    /// Who runs the trial. The core is told whether one is in force: while it is, the driving controller's identity waits (PS5a).
    private var owner: ObjectIdentifier? { didSet { core.padTrialActive = owner != nil } }
    private var before: Before?
    private var pattern: PadTrialPattern = .off
    /// The identity the trial asked for. A pattern runs only on that pad: if the Xbox pad stands in for a refused one, there is no pattern.
    private var trialIdentity: PadIdentity?
    private var waiting: [(reply: (EngineReply) -> Void, timer: SinkTimer)] = []

    init(core: EngineCore, scheduler: SinkScheduler) {
        self.core = core
        self.scheduler = scheduler
        core.onPadStateForTrial = { [weak self] state in self?.padStateChanged(state) }
    }

    /// Whether a trial is in force (the tests').
    var isActive: Bool { core.queue.sync { owner != nil } }

    func padTrial(identity: String?, pattern: PadTrialPattern, context: EngineCallContext,
                  reply: @escaping (EngineReply) -> Void) {
        let scope = context.scope
        core.queue.async { [self] in handle(identity: identity, pattern: pattern, scope: scope, reply: reply) }
    }

    // MARK: On the core's queue

    private func handle(identity: String?, pattern: PadTrialPattern, scope: ConnectionScopedState,
                        reply: @escaping (EngineReply) -> Void) {
        dispatchPrecondition(condition: .onQueue(core.queue))
        let me = ObjectIdentifier(scope)
        guard let id = identity else {
            // Put the earlier pad back (idempotent: nothing to put back is fine).
            if owner == me { restore(why: "put back by the app"); scope.drop(Self.scopeKey) }
            return answer(reply)
        }
        guard let wanted = PadIdentity.named(id) else { return reply(.failure("unknown pad identity \(id)")) }
        if let o = owner, o != me { return reply(.failure("another connection is running a pad trial")) }
        if owner == nil {
            owner = me
            before = Before(identity: core.sink.desiredIdentity, heldOff: core.autoPublishHeldOff)
            Self.log.notice("pad trial: began (before: \(self.before?.identity?.id ?? "no pad", privacy: .public); trial pad \(wanted.id, privacy: .public), nothing saved)")
            scope.hold(Self.scopeKey) { [weak self] in
                guard let self else { return }
                self.core.queue.async { if self.owner == me { self.restore(why: "the connection ended") } }
            }
        }
        core.sink.stopTestPattern()
        self.pattern = pattern
        trialIdentity = wanted
        if core.sink.desiredIdentity != wanted || core.publishedIdentityID != wanted.id { core.publishTrial(wanted) }
        applyPatternIfPublished()
        answer(reply)
    }

    /// Puts what was published before back and ends the trial.
    private func restore(why: String) {
        dispatchPrecondition(condition: .onQueue(core.queue))
        guard let b = before else { owner = nil; return }
        owner = nil
        before = nil
        pattern = .off
        trialIdentity = nil
        core.sink.stopTestPattern()
        Self.log.notice("pad trial: ended (\(why, privacy: .public)); putting back \(b.identity?.id ?? "no pad", privacy: .public)")
        if let identity = b.identity {
            if core.sink.desiredIdentity != identity || core.publishedIdentityID != identity.id { core.publishTrial(identity) }
        } else {
            core.unpublishTrial(heldOff: b.heldOff)
        }
        core.padTrialEnded()                // PS5a: the driving controller's identity applies again (after its churn guard)
    }

    private var settled: Bool {
        switch core.padState {
        case .published, .off, .error: return true
        case .publishing, .blockedDuplicate: return false
        }
    }

    private func answer(_ reply: @escaping (EngineReply) -> Void) {
        if settled { return reply(Self.reply(core)) }
        let timer = scheduler.after(Self.settleLimit) { [weak self] in
            guard let self else { return }
            // Not up in time: answer with what is true now.
            let late = self.waiting
            self.waiting.removeAll()
            for w in late { w.reply(Self.reply(self.core)) }
        }
        waiting.append((reply, timer))
    }

    private static func reply(_ core: EngineCore) -> EngineReply {
        EngineReply(ok: true, padIdentity: core.publishedIdentityID, padNote: core.padNote)
    }

    private func padStateChanged(_ state: PadPublishState) {
        dispatchPrecondition(condition: .onQueue(core.queue))
        guard settled else { return }
        applyPatternIfPublished()
        let ready = waiting
        waiting.removeAll()
        for w in ready { w.timer.cancel(); w.reply(Self.reply(core)) }
    }

    private func applyPatternIfPublished() {
        guard owner != nil, case .published(let id) = core.padState, id == trialIdentity?.id else { return }
        switch pattern {
        case .off: break
        case .once: core.sink.runTestPattern(loop: false, guide: false)
        case .loop: core.sink.runTestPattern(loop: true, guide: false)
        case .guideOnce: core.sink.pressGuideOnce()
        }
        pattern = .off                      // taken: a later state change does not start it again
    }
}
