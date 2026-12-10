import Foundation

/// O7l: the receiver's keyboard interface (report 1, the key list: paddles, side buttons, G-keys) sends transitions that never happened on the
/// button: a "press" of 2 ms, or a release and a new press within 2 ms of each other while the button stayed held (the owner's recording of
/// 2026-12-10). Used as they come, they drop a held Button Shifter out for an instant (a face button pressed then gets its Base value) and fire a
/// learned control's key twice.
///
/// This type sits between the raw key reports and the pad's key state. Every element of a watched report (each G-key bit and each keyboard-page
/// usage, learned or not) has a raw state (what the last report said) and an effective state (what the pad is told). The effective state follows
/// the raw one only once the raw state has been stable for `downNs` (going down) or `upNs` (going up): a press shorter than `downNs` is never
/// seen, and a release followed by a press of the same element within `upNs` is no release at all.
///
/// Confined to the engine's queue (the scheduler's blocks run there). One timer at most for the keys, set at the earliest pending deadline and
/// there only while some element is pending; one more (the notice's) only while something was ignored in the window.
final class OmegaKeyDebounce {
    /// How long a raw press must hold before the element is down.
    static let downNs: UInt64 = 10_000_000
    /// How long a raw release must hold before the element is up.
    static let upNs: UInt64 = 30_000_000
    /// The notice window: at most one notice of ignored transitions in it.
    static let noticeIntervalNs: UInt64 = 60_000_000_000

    /// The notice's text for the counts of one window.
    static func noticeText(presses: Int, releases: Int) -> String {
        "keys: ignored \(presses) phantom presses and \(releases) phantom releases in the last minute (under \(downNs / 1_000_000) ms down / \(upNs / 1_000_000) ms up)"
    }

    private enum Element: Hashable {
        case gKey(report: Int, bit: Int)
        case usage(report: Int, usage: Int)
        var report: Int {
            switch self { case .gKey(let r, _), .usage(let r, _): return r }
        }
    }

    /// An element is in `states` while it is effectively down or its raw state differs from its effective one.
    private struct State {
        var raw: Bool
        var effective: Bool
        /// When `raw` last changed (meaningful while it differs from `effective`).
        var since: UInt64
    }

    private struct RawReport {
        var bits: UInt8
        var usages: [Int]
    }

    private let scheduler: SinkScheduler
    private let clock: () -> UInt64
    /// Told, on the queue, the effective state of a report whenever it changed: its G-key mask and the usages down (sorted).
    var onEffective: (_ reportID: Int, _ bits: UInt8, _ usages: [Int]) -> Void = { _, _, _ in }
    /// Told the notice's text (at most once a minute).
    var notice: (String) -> Void = { _ in }

    private var raw: [Int: RawReport] = [:]
    private var states: [Element: State] = [:]
    private var timer: SinkTimer?
    private var timerDue: UInt64?
    private var noticeTimer: SinkTimer?
    private var epoch = 0
    private var phantomPresses = 0
    private var phantomReleases = 0

    init(scheduler: SinkScheduler, clock: @escaping () -> UInt64) {
        self.scheduler = scheduler
        self.clock = clock
        raw.reserveCapacity(4)
        states.reserveCapacity(32)
    }

    /// True while an element waits for its time (a test's view).
    var hasPending: Bool { timer != nil }

    // MARK: Raw reports

    /// One raw report of `reportID`: its G-key mask and every keyboard-page usage down. Records what changed and schedules the evaluation.
    func report(id reportID: Int, bits: UInt8, usages: [Int]) {
        let now = clock()
        let before = raw[reportID]
        let oldBits = before?.bits ?? 0
        let diff = oldBits ^ bits
        if diff != 0 {
            for bit in 0..<8 where diff & (1 << UInt8(bit)) != 0 {
                flip(.gKey(report: reportID, bit: bit), down: bits & (1 << UInt8(bit)) != 0, at: now)
            }
        }
        let oldUsages = before?.usages ?? []
        for u in usages where !oldUsages.contains(u) { flip(.usage(report: reportID, usage: u), down: true, at: now) }
        for u in oldUsages where !usages.contains(u) { flip(.usage(report: reportID, usage: u), down: false, at: now) }
        raw[reportID] = RawReport(bits: bits, usages: usages)
        reschedule(now: now)
    }

    private func flip(_ element: Element, down: Bool, at now: UInt64) {
        guard var s = states[element] else {
            if down { states[element] = State(raw: true, effective: false, since: now) }      // a release of an element nobody said was down: nothing
            return
        }
        s.raw = down
        s.since = now
        if s.raw == s.effective {
            // The raw state came back before its time: a press (effective up, raw back up) or a release (effective down, raw back down) is ignored.
            if down { phantomReleases += 1 } else { phantomPresses += 1 }
            noteIgnored()
            if s.effective { states[element] = s } else { states[element] = nil }
        } else {
            states[element] = s
        }
    }

    // MARK: The evaluation

    private func deadline(of s: State) -> UInt64 { s.since + (s.raw ? Self.downNs : Self.upNs) }

    private func earliestDeadline() -> UInt64? {
        var best: UInt64?
        for s in states.values where s.raw != s.effective {
            let d = deadline(of: s)
            if best == nil || d < best! { best = d }
        }
        return best
    }

    /// One timer, at the earliest pending deadline; none while nothing is pending.
    private func reschedule(now: UInt64) {
        guard let due = earliestDeadline() else { cancelTimer(); return }
        if timer != nil, let d = timerDue, d <= due { return }              // the one that is set fires first and sets the next
        cancelTimer()
        timerDue = due
        timer = scheduler.after(due > now ? due - now : 0) { [weak self] in self?.fire() }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        timerDue = nil
    }

    private func fire() {
        timer = nil
        timerDue = nil
        let now = clock()
        var changed: [Int] = []
        var i = states.values.startIndex
        while i != states.values.endIndex {
            let s = states.values[i]
            if s.raw != s.effective, now >= deadline(of: s) {
                states.values[i].effective = s.raw
                let r = states.keys[i].report
                if !changed.contains(r) { changed.append(r) }
            }
            i = states.values.index(after: i)
        }
        states = states.filter { $0.value.raw || $0.value.effective }
        if !changed.isEmpty {
            let startEpoch = epoch
            let reports = changed.map { effective(of: $0) }
            for r in reports {
                guard epoch == startEpoch else { return }                   // the callback cleared everything: nothing later fires
                onEffective(r.id, r.bits, r.usages)
            }
        }
        reschedule(now: clock())
    }

    private func effective(of reportID: Int) -> (id: Int, bits: UInt8, usages: [Int]) {
        var bits: UInt8 = 0
        var usages: [Int] = []
        for (element, s) in states where s.effective {
            switch element {
            case .gKey(let r, let bit): if r == reportID { bits |= 1 << UInt8(bit) }
            case .usage(let r, let u): if r == reportID { usages.append(u) }
            }
        }
        usages.sort()
        return (reportID, bits, usages)
    }

    // MARK: Clearing

    /// Everything the pad let go of: no element, raw or effective, is remembered, and the key timer is gone (nothing fires later).
    func reset() {
        epoch += 1
        raw.removeAll(keepingCapacity: true)
        states.removeAll(keepingCapacity: true)
        cancelTimer()
    }

    /// The pad is going away: both timers stop.
    func shutdown() {
        reset()
        noticeTimer?.cancel()
        noticeTimer = nil
    }

    // MARK: The notice

    private func noteIgnored() {
        guard noticeTimer == nil else { return }
        noticeTimer = scheduler.after(Self.noticeIntervalNs) { [weak self] in self?.flushNotice() }
    }

    private func flushNotice() {
        noticeTimer = nil
        guard phantomPresses > 0 || phantomReleases > 0 else { return }
        let text = Self.noticeText(presses: phantomPresses, releases: phantomReleases)
        phantomPresses = 0
        phantomReleases = 0
        notice(text)
    }
}
