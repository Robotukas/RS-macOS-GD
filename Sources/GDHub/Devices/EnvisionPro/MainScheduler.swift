import Foundation

/// Delayed work on the main actor, behind a seam so tests drive the takeover's timers (keep-alive, light rewrite) and the
/// Cmd-Q deadline with a clock they advance themselves. `after` returns a closure that cancels the work if it has not run
/// yet. Only until C1b: the takeover then runs on `ControlActor` and uses `ControlScheduler` like the control does.
struct MainScheduler {
    var after: @MainActor (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void

    static let real = MainScheduler { delay, work in
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
}
