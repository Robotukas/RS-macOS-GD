import Foundation

/// Which pad identity the app reads back (Developer's reader, run core and judge). In engine mode the ENGINE says what it published
/// (`EngineEvent.padIdentity`, the status, a trial's answer): the app never takes it from the `vhid.pad.identity` defaults key, which a trial does
/// not write. In the app's own (in-app) mode no engine speaks, and the sink the app owns saves what it publishes, so the key is the truth.
final class PadIdentityFollow: @unchecked Sendable {
    static let shared = PadIdentityFollow()

    private struct Said { var following = false; var id: String?; var note: String? }
    private let box = Locked(Said())

    /// The engine said which identity it publishes (nil: none) and the note about the pad. Any thread.
    func engineSays(id: String?, note: String?) {
        box.update { $0 = Said(following: true, id: id, note: note) }
    }

    /// The engine is not heard from any more (the link is gone for good, or the app took the pad over): back to the saved identity.
    func engineGone() { box.update { $0 = Said() } }

    var note: String? { box.get().note }
    var isFollowingEngine: Bool { box.get().following }

    /// The identity to read now.
    func current(defaults: UserDefaults = .standard) -> PadIdentity {
        let said = box.get()
        if said.following { return said.id.flatMap(PadIdentity.named) ?? .default }
        return PadIdentity.named(defaults.string(forKey: VirtualPadSink.identityKey) ?? "") ?? .default
    }
}
