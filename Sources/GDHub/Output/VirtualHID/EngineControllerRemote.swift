import Foundation
import os

/// The app's side of the controller commands in engine mode (controller-in-engine-plan, C3a, item 4): the sleep preset, the
/// Controller menu's give-back and "read the slot soon" become commands on the link. The engine runs them on its `ControlActor`
/// in the order they arrive here (the link is one ordered connection) and answers within the deadlines of `EngineCommand`; the
/// installed app is the only peer it accepts them from (`EnginePeerPolicy`), and a refusal comes back as a reply or an event that
/// this logs and passes to `onFailure`.
final class EngineControllerRemote: ControllerRemote, @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    private let link: EngineLink
    private let makeOpID: @Sendable () -> String
    /// Called (on any thread) with a sentence when a command did not go through.
    var onFailure: (@Sendable (String) -> Void)?

    init(link: EngineLink, makeOpID: @escaping @Sendable () -> String = { UUID().uuidString }) {
        self.link = link
        self.makeOpID = makeOpID
    }

    func apply(_ setting: SleepSetting) {
        operation(.applySleep(opID: makeOpID(), setting: setting), what: "sleep setting")
    }

    func giveBack() {
        operation(.giveBack(opID: makeOpID()), what: "give back")
    }

    func setHold(_ on: Bool) {
        operation(.holdSetting(opID: makeOpID(), on: on), what: "setting")
    }

    /// The profile chip's menu, "Edit mapping" and a deleted profile's replacement: the engine switches to profile `id` now and writes only its state
    /// file. A refusal (an older engine, an id it does not know, a copy that may not change the controller) is logged and passed to `onFailure`.
    func selectProfile(id: String) {
        link.send(.selectProfile(id: id)) { [weak self] reply in
            guard !reply.ok else { return }
            let why = reply.error ?? "no answer"
            Self.log.notice("link: profile not switched: \(why, privacy: .public)")
            self?.onFailure?("The engine did not switch the profile: \(why)")
        }
    }

    /// The same for a controller other than the Envision (its page's chip, "Edit mapping", a deleted profile's replacement): the engine switches
    /// controller `device`'s own active profile to `id`. A refusal is logged and passed to `onFailure` as above.
    func selectProfile(id: String, device: String) {
        link.send(.selectDeviceProfile(device: device, id: id)) { [weak self] reply in
            guard !reply.ok else { return }
            let why = reply.error ?? "no answer"
            Self.log.notice("link: profile of \(device, privacy: .public) not switched: \(why, privacy: .public)")
            self?.onFailure?("The engine did not switch the profile: \(why)")
        }
    }

    /// The "editing" level (docs/plans/app-profiles-plan.md, P5): what this copy last asked for, so a change goes over the link once and a new
    /// connection can say it again.
    private let editing = Locked(false)

    /// Mapping mode, a learn, Edit layout or a Developer run is open (or no longer): the engine switches no profile while it is on. Sent only when
    /// it changed; the engine's copy ends with the connection, so `editingAgain` repeats it after a reconnect.
    func setEditing(_ on: Bool) {
        guard editing.update({ let changed = $0 != on; $0 = on; return changed }) else { return }
        sendEditing(on)
    }

    /// The link is up again (a reconnect, or a new engine): the level the engine held for the old connection is gone, so it is asked for again.
    func editingAgain() {
        if editing.get() { sendEditing(true) }
        if developerRun.get() { sendDeveloperRun(true) }
    }

    /// A Developer run is open (or no longer), apart from the editing level (O7d): the engine's touchpad-as-trackpad works while Mapping is open and
    /// with GDHub in front, but not in a Developer run. Sent only when it changed.
    private let developerRun = Locked(false)
    func setDeveloperRun(_ on: Bool) {
        guard developerRun.update({ let changed = $0 != on; $0 = on; return changed }) else { return }
        sendDeveloperRun(on)
    }

    private func sendDeveloperRun(_ on: Bool) {
        link.send(.setDeveloperRun(on: on)) { reply in
            if !reply.ok { Self.log.notice("link: developer-run level not taken: \(reply.error ?? "?", privacy: .public)") }
        }
    }

    private func sendEditing(_ on: Bool) {
        link.send(.setEditing(on: on)) { reply in
            if !reply.ok { Self.log.notice("link: editing level not taken: \(reply.error ?? "?", privacy: .public)") }
        }
    }

    /// Developer mode's row 24 (`keys-mouse-reach`): asks the engine to type `gdhub`, move the pointer in a 200 px square and right-click, 5 s
    /// from now. `completion(ok, detail)` is called once, from the link's queue: at once with `ok: false` and the reason when the engine refuses
    /// (the permission is missing, an old engine, a copy that may not change the controller), else when the test has run.
    func postTestInput(completion: @escaping @Sendable (Bool, String?) -> Void) { postTest(completion: completion) { .postTestInput(opID: $0) } }

    /// Row 24 version 3: after 5 s the engine types HID usages 0x35, space and 0x64. Answered like `postTestInput`.
    func postTestKeys(completion: @escaping @Sendable (Bool, String?) -> Void) { postTest(completion: completion) { .postTestKeys(opID: $0) } }

    /// Row 24 version 3: after 5 s the engine turns the wheel 5 steps up. Answered like `postTestInput`.
    func postTestWheel(completion: @escaping @Sendable (Bool, String?) -> Void) { postTest(completion: completion) { .postTestWheel(opID: $0) } }

    private func postTest(completion: @escaping @Sendable (Bool, String?) -> Void, command: (String) -> EngineCommand) {
        let opID = makeOpID()
        testInputs.update { $0[opID] = completion }
        link.send(command(opID)) { [weak self] reply in
            guard !reply.ok else { return }          // accepted: the result comes as an event
            let why = reply.error ?? "no answer"
            Self.log.notice("link: keys and mouse test refused: \(why, privacy: .public)")
            self?.finishTestInput(opID: opID, ok: false, detail: why)
        }
    }

    /// Developer mode's rows 22-24: the engine holds a set of test profiles for the run (with `app`, a bundle id, that app has its own list), or puts
    /// the owner's back (`on: false`). `completion(ok, detail)` is called once, from the link's queue: `ok: false` with the reason when the engine
    /// refuses (an older engine, a copy that may not change the controller) or does not answer. The set ends with the connection by itself.
    func setTestProfiles(on: Bool, app: String?, completion: @escaping @Sendable (Bool, String?) -> Void) {
        link.send(.setTestProfiles(on: on, app: app)) { reply in
            if !reply.ok { Self.log.notice("link: test profiles not taken: \(reply.error ?? "?", privacy: .public)") }
            completion(reply.ok, reply.ok ? nil : (reply.error ?? "no answer"))
        }
    }

    /// Developer's "Hold a test key for 10 s": the engine holds F18 for `seconds` through the way keys go out now, then lets go (the stuck-key
    /// measurement). `completion(ok, detail)` is called once from the link's queue, when the engine has the key down (or refused, with the reason).
    func holdTestKey(seconds: Double, completion: @escaping @Sendable (Bool, String?) -> Void) {
        link.send(.holdTestKey(seconds: seconds)) { reply in
            if !reply.ok { Self.log.notice("link: test key refused: \(reply.error ?? "?", privacy: .public)") }
            completion(reply.ok, reply.ok ? nil : (reply.error ?? "no answer"))
        }
    }

    /// Developer's PlayStation pad trial (docs/plans/ps-pad-identity-plan.md, D4): publishes `identity` for this connection without saving it, or (nil)
    /// puts the earlier pad back, and sets the pad's test pattern. `completion(ok, words)` is called once from the link's queue: the pad the engine
    /// now publishes and its note, or the refusal ("unsupported command" from an older engine). The answer also tells the app which pad to read.
    func padTrial(identity: String?, pattern: PadTrialPattern, completion: @escaping @Sendable (Bool, String?) -> Void) {
        link.send(.padTrial(identity: identity, pattern: pattern)) { reply in
            guard reply.ok else {
                let why = reply.error ?? "no answer"
                Self.log.notice("link: pad trial refused: \(why, privacy: .public)")
                return completion(false, why)
            }
            PadIdentityFollow.shared.engineSays(id: reply.padIdentity, note: reply.padNote)
            completion(true, Self.padTrialWords(reply))
        }
    }

    /// Developer's check of the key silence (docs/plans/omega-plan.md V3.5, P2): the engine switches off the keys of the G-keys `controls` names on
    /// `device`'s receiver (none puts them back). `completion(ok, words)` is called once from the link's queue: what the engine did, or the refusal
    /// ("unsupported command" from an older engine). The probe ends with the connection by itself.
    func keyMuteProbe(device: String, controls: [String], completion: @escaping @Sendable (Bool, String?) -> Void) {
        link.send(.keyMuteProbe(device: device, controls: controls)) { reply in
            guard reply.ok else {
                let why = reply.error ?? "no answer"
                Self.log.notice("link: key silence probe refused: \(why, privacy: .public)")
                return completion(false, why)
            }
            completion(true, reply.note)
        }
    }

    /// What a pad trial's answer says, in words for the run report: "published dualsense-usb" or "no pad published", then the note.
    static func padTrialWords(_ reply: EngineReply) -> String {
        let pad = reply.padIdentity.map { "published \($0)" } ?? "no pad published"
        return [pad, reply.padNote].compactMap { $0 }.joined(separator: "; ")
    }

    private let testInputs = Locked<[String: @Sendable (Bool, String?) -> Void]>([:])

    private func finishTestInput(opID: String, ok: Bool, detail: String?) {
        if let done = testInputs.update({ $0.removeValue(forKey: opID) }) { done(ok, detail) }
    }

    func refreshProfileSoon() {
        link.send(.refreshProfile) { reply in
            if !reply.ok { Self.log.notice("link: profile refresh refused: \(reply.error ?? "?", privacy: .public)") }
        }
    }

    /// An operation is answered "accepted" at once; its result is an event (`noteOperationFinished`).
    private func operation(_ command: EngineCommand, what: String) {
        link.send(command) { [weak self] reply in
            guard !reply.ok else { return }
            let why = reply.error ?? "no answer"
            Self.log.notice("link: \(what, privacy: .public) not accepted: \(why, privacy: .public)")
            self?.onFailure?("The engine did not take the \(what): \(why)")
        }
    }

    /// The result event of an operation: a failure is logged and shown; success needs nothing (the engine's status already says).
    func noteOperationFinished(opID: String, ok: Bool, detail: String?) {
        if testInputs.get()[opID] != nil { finishTestInput(opID: opID, ok: ok, detail: detail); return }
        guard !ok else { return }
        Self.log.notice("link: operation \(opID, privacy: .public) failed: \(detail ?? "?", privacy: .public)")
        onFailure?(detail.map { "The controller change did not finish: \($0)" } ?? "The controller change did not finish")
    }
}
