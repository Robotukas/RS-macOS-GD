import Foundation

/// What the trackpad asks of GDHub's mouse output: the poster's side (`OutputPoster` conforms; the tests use a recorder). Every call may come from
/// the pad's queue and is handed on to the poster's own; nothing is posted without the poster's gates (the macOS permission or the driver's mouse, GDHub
/// in front, the editing level, a Developer run).
protocol TrackpadPosting: AnyObject {
    /// The pointer moves by whole pixels (a drag while a button is held).
    func trackpadMove(dx: Int, dy: Int)
    /// The click's button goes down or up (held while the pad is pressed).
    func trackpadButton(_ button: MouseButton, down: Bool)
    /// A tap: down, and up again after `TrackpadTuning.tapHoldNs`.
    func trackpadTap(_ button: MouseButton)
    /// The page moves by whole pixels (positive: right, down), in the phase of its gesture.
    func trackpadScroll(dx: Int, dy: Int, phase: ScrollPhase)
}

/// The touchpad as a trackpad, from samples to mouse output (docs/plans/omega-plan.md, O7d): `TrackpadRecogniser` says what the fingers mean, this
/// makes it whole pixels (the fraction carries to the next one), keeps moves and scrolls to a post every few milliseconds (the pad reports hundreds
/// a second) and hands them to `TrackpadPosting`. Confined to the pad's queue.
final class TrackpadDriver {
    private let poster: TrackpadPosting
    private let macNatural: () -> Bool
    private var settings = TouchSettings.standard
    private var recogniser = TrackpadRecogniser()

    private var moveX = 0.0, moveY = 0.0
    private var lastMoveAt: UInt64 = 0
    private var scrollX = 0.0, scrollY = 0.0
    private var lastScrollAt: UInt64 = 0
    private var scrollBegan = false

    /// - Parameter macNatural: the Mac's own scroll direction, asked when a touch begins (`MacScrollSetting.isNatural`).
    init(poster: TrackpadPosting, macNatural: @escaping () -> Bool = MacScrollSetting.isNatural) {
        self.poster = poster
        self.macNatural = macNatural
    }

    /// The profile's settings (mode aside: the caller feeds this only in Trackpad mode). What was held is let go first.
    func configure(_ settings: TouchSettings) {
        guard settings != self.settings else { return }
        reset()
        self.settings = settings
        recogniser.config = TrackpadRecogniser.Config(settings, macNatural: macNatural())
    }

    /// One sample of the touch report, at time `t` (ns). `clickIsTrackpad`: a press of the pad is a click of ours (the half has no pick of its own).
    func feed(_ s: TouchSample, atNs t: UInt64, clickIsTrackpad: Bool) {
        if recogniser.isIdle, s.anyDown {
            // A new touch: it takes the Mac's scroll direction as it is now.
            recogniser.config = TrackpadRecogniser.Config(settings, macNatural: macNatural())
        }
        for event in recogniser.step(s, atNs: t, clickIsTrackpad: clickIsTrackpad) { apply(event, at: t) }
        if !s.anyDown { flushMove() }
    }

    /// Everything let go (the pad is not driven any more, a reader went, the settings changed): the click comes up, a scroll ends, what was left over
    /// is dropped.
    func reset() {
        let events = recogniser.reset()
        for event in events { apply(event, at: lastMoveAt) }
        moveX = 0; moveY = 0
        scrollX = 0; scrollY = 0
        scrollBegan = false
    }

    private func apply(_ event: TrackpadEvent, at t: UInt64) {
        switch event {
        case .move(let dx, let dy):
            moveX += dx; moveY += dy
            if t &- lastMoveAt >= TrackpadTuning.postIntervalNs { flushMove(); lastMoveAt = t }
        case .button(let b, let down):
            flushMove()                                        // the click is where the pointer is by now
            poster.trackpadButton(b, down: down)
        case .tap(let b):
            flushMove()
            poster.trackpadTap(b)
        case .scroll(let dx, let dy, let phase):
            scroll(dx: dx, dy: dy, phase: phase, at: t)
        }
    }

    /// Posts the whole pixels of what the pointer has to move; the fraction stays.
    private func flushMove() {
        let dx = Int(moveX.rounded(.towardZero)), dy = Int(moveY.rounded(.towardZero))
        guard dx != 0 || dy != 0 else { return }
        moveX -= Double(dx); moveY -= Double(dy)
        poster.trackpadMove(dx: dx, dy: dy)
    }

    private func scroll(dx: Double, dy: Double, phase: ScrollPhase, at t: UInt64) {
        switch phase {
        case .began:
            scrollX = dx; scrollY = dy
            scrollBegan = true
            lastScrollAt = t
            postScroll(.began)
        case .changed:
            scrollX += dx; scrollY += dy
            guard scrollBegan, t &- lastScrollAt >= TrackpadTuning.scrollIntervalNs else { return }
            lastScrollAt = t
            postScroll(.changed)
        case .ended:
            guard scrollBegan else { return }
            let x = Int(scrollX.rounded(.towardZero)), y = Int(scrollY.rounded(.towardZero))
            if x != 0 || y != 0 { poster.trackpadScroll(dx: x, dy: y, phase: .changed) }     // what is left goes before the end
            scrollBegan = false
            scrollX = 0; scrollY = 0
            poster.trackpadScroll(dx: 0, dy: 0, phase: .ended)
        }
    }

    private func postScroll(_ phase: ScrollPhase) {
        let x = Int(scrollX.rounded(.towardZero)), y = Int(scrollY.rounded(.towardZero))
        scrollX -= Double(x); scrollY -= Double(y)
        guard phase == .began || x != 0 || y != 0 else { return }
        poster.trackpadScroll(dx: x, dy: y, phase: phase)
    }
}
