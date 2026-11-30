import Foundation
import Dispatch

/// The actor the controller's control channel runs on (controller-in-engine-plan, C1). Its executor is one serial dispatch
/// queue, so the channel's work never waits for the main thread or the engine's `vhidQueue` (a `SetReport` can block), and
/// it keeps `async`/`await`, which the control channel is written in. The queue is not the engine's `controlQueue`: that
/// name belongs to the SIGTERM handler.
///
/// This file and `EnvisionProControl.swift` move into the engine process in C3, so they import nothing but Foundation and
/// Dispatch (and `os`), and `EngineIsolationTests` scans them.
@globalActor
actor ControlActor {
    static let shared = ControlActor()

    /// Serial. `.userInitiated`: a reply is waited for with a 0.6 s timeout, so it must not queue behind background work.
    nonisolated static let queue = DispatchSerialQueue(label: "com.interlinked.gdhub.control-actor", qos: .userInitiated)

    nonisolated var unownedExecutor: UnownedSerialExecutor { Self.queue.asUnownedSerialExecutor() }

    /// Runs `body` on the actor, in the order of the calls. A `Task` per call gives no such order, and the status changes and
    /// the replies of the controller must arrive in the order they happened.
    nonisolated static func post(_ body: @escaping @Sendable @ControlActor () -> Void) {
        // The block runs on the actor's own queue, so it is isolated to the actor; the compiler cannot see that from a plain
        // dispatch block, hence the cast (the same two function types differ only in their isolation).
        let run = unsafeBitCast(body, to: (@Sendable () -> Void).self)
        queue.async { run() }
    }

    /// Runs `work` on the actor after `delay` seconds. The returned closure cancels it if it has not run yet (it may be called
    /// from any thread).
    nonisolated static func after(_ delay: TimeInterval, _ work: @escaping @ControlActor () -> Void) -> () -> Void {
        let run = unsafeBitCast(work, to: (@Sendable () -> Void).self)
        let item = DispatchWorkItem { run() }
        queue.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    /// Runs `work` on the actor every `interval` seconds, the first time after one interval. The returned closure stops it.
    nonisolated static func every(_ interval: TimeInterval, _ work: @escaping @ControlActor () -> Void) -> () -> Void {
        let run = unsafeBitCast(work, to: (@Sendable () -> Void).self)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { run() }
        timer.resume()
        return { timer.cancel() }
    }
}

extension ControlActor {
    /// A job on the actor that does nothing: awaiting it returns after every job queued before it ran (tests use it to let the
    /// channel's work finish).
    @ControlActor static func barrier() {}
}
