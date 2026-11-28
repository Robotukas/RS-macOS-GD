import Foundation
import Combine

/// Whether the Mac's default output is muted, as a live published value (the Mute light of the lights description reads it).
/// Observation only: nothing here sets a volume or a mute.
///
/// It owns its own `VolumeObserving`: `CoreAudioVolumeObserver` serves one subscriber (`start` is guarded, `stop` clears the
/// handler), and a Developer session makes one of its own. Events arrive on the observer's queue and are hopped to the
/// main queue in order. Tests hand it a fake observer.
@MainActor
final class HostAudioState: ObservableObject {
    /// nil when the default output has no mute switch (or there is no default output).
    @Published private(set) var outputMuted: Bool?

    private let observer: VolumeObserving
    private var started = false

    init(observer: VolumeObserving = CoreAudioVolumeObserver()) {
        self.observer = observer
        outputMuted = Self.mute(of: observer.currentState())
    }

    /// Begins following the default output (device changes included). Does nothing the second time.
    func start() {
        guard !started else { return }
        started = true
        outputMuted = Self.mute(of: observer.currentState())
        observer.start { [weak self] event in
            // From the observer's queue: one main-queue hop per event keeps their order.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(event.state) } }
        }
    }

    func stop() {
        guard started else { return }
        started = false
        observer.stop()
    }

    deinit {
        // The observer's handler holds `self` weakly; stop it so a real one releases its CoreAudio listeners.
        if started { observer.stop() }
    }

    private func apply(_ state: VolumeState) {
        guard started else { return }
        let muted = Self.mute(of: state)
        if muted != outputMuted { outputMuted = muted }
    }

    static func mute(of state: VolumeState) -> Bool? {
        state.deviceID != nil && state.hasMute ? state.muted : nil
    }
}
