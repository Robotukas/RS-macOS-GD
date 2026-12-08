import Foundation

// A controller's touchpad as a Mac trackpad (docs/plans/omega-plan.md, O7d; mockup E v2, docs/mockups/omega-trackpad.html): what the fingers of
// the touch report (`TouchSample`) mean. Foundation only, pure, engine-safe: it is fed samples with the time they came at and says what to do;
// `TrackpadDriver` turns that into mouse output and `OutputPoster` posts it. Nothing here names a device.

/// The numbers the gestures are made of. They are a first guess measured against nothing but the pad's ranges (X 0-1919, Y 0-1079, about 32
/// counts to the millimetre on a DualSense-sized pad): the owner's hands decide. Every one is a constant here and nowhere else.
enum TrackpadTuning {
    /// Pointer pixels for one count of finger travel at Medium speed and no acceleration; the profile's speed multiplies it (Slow 0.6, Medium 1,
    /// Fast 1.6, Faster 2.4). A full pad width (1920 counts) is about 670 px at Medium when the finger is slow.
    static let pixelsPerCount = 0.35
    /// Acceleration, as a trackpad has it: the pointer gains `1 + min(speed / accelerationRef, accelerationMax)` of its pixels, speed being the
    /// finger's, in counts a second, smoothed over `speedSmoothingNs`. A flick of 6000 counts a second (about 190 mm/s) doubles it; the most is 2.5 times.
    static let accelerationRef = 6000.0
    static let accelerationMax = 1.5
    static let speedSmoothingNs = 20_000_000.0
    /// After a pause this long the finger's speed starts again from nothing.
    static let speedIdleNs: UInt64 = 100_000_000
    /// A finger that has just touched moves nothing until it has travelled this far (about a quarter of a millimetre): a tap does not nudge the pointer.
    static let slopCounts = 8.0
    /// A tap: a light touch that lifts within this long, never travelled further than `tapMaxTravel` (about 2 mm), and was never pressed down.
    static let tapMaxNs: UInt64 = 220_000_000
    static let tapMaxTravel = 60.0
    /// A two-finger tap: both fingers down within `twoFingerLandGapNs` of each other, the first lift within this long of the first touch.
    static let twoFingerTapMaxNs: UInt64 = 300_000_000
    static let twoFingerLandGapNs: UInt64 = 150_000_000
    /// How long a tap's click is held before it is let go (the poster does it).
    static let tapHoldNs: UInt64 = 30_000_000
    /// Scroll: page pixels for one count of the two fingers' mean travel (a 30 mm swipe is about 430 px), before the Mac's own scroll acceleration.
    static let scrollPixelsPerCount = 0.45
    /// Two fingers have to travel this far (mean) before a scroll starts; the first travel decides the axis: one that dominates the other this
    /// many times keeps that axis alone for the whole scroll, else the scroll is free in both.
    static let scrollStartTravel = 24.0
    static let scrollAxisRatio = 2.5
    /// The least time between two moves or two scrolls the poster is given (the carry of what is left over goes with the next).
    static let postIntervalNs: UInt64 = 4_000_000
    static let scrollIntervalNs: UInt64 = 8_000_000
}

/// Where a smooth scroll is in its gesture: the fingers began, are moving, ended. A sink that posts phases tells the app so (momentum is not made).
enum ScrollPhase: String, Equatable, Sendable {
    case began, changed, ended
}

/// What the recogniser asks for.
enum TrackpadEvent: Equatable, Sendable {
    /// The pointer moves by this many pixels (fractions carry to the next move; positive: right, down).
    case move(dx: Double, dy: Double)
    /// The click's button goes down or up (held while the pad is pressed: a slide while it is down is a drag).
    case button(MouseButton, down: Bool)
    /// A tap: the button goes down and up.
    case tap(MouseButton)
    /// The page moves with the fingers (natural) or against them: this many pixels in the page's own directions (positive: right, down).
    case scroll(dx: Double, dy: Double, phase: ScrollPhase)
}

/// The gestures of a touchpad as a trackpad (mockup E v2, section 2):
///
/// - **One finger slides:** the pointer moves with it, relative, by the finger's own travel at the profile's speed and an acceleration curve
///   (`TrackpadTuning`). A finger that lands moves nothing, a finger that lifts leaves the other where it is (fingers are told by their contact id,
///   so a swap of the two report slots changes nothing), and nothing moves until a finger has travelled `slopCounts`.
/// - **Press the pad** (the pad's own click, told by `clickIsTrackpad`): left click; with two fingers on the pad: right click. Held while the pad is
///   down, so press and slide is a drag. A press the half's own pick takes (`clickIsTrackpad` false) is not ours to click, and still counts as a
///   press: it is never a tap.
/// - **Tap** (Tap to click on): one finger, light and short and still: left click. **Two-finger tap:** both fingers, light, short and still: right click.
/// - **Two fingers slide** (Two-finger scroll on): the page scrolls with their mean travel, in every direction, with the phases of a gesture; a lift of
///   either finger ends it, and the finger left moves nothing until every finger is off.
///
/// Time is the sample's: the recogniser never reads a clock.
struct TrackpadRecogniser {
    struct Config: Equatable, Sendable {
        /// The profile's speed multiplier (`TouchSettings.Speed.gain`).
        var speed = 1.0
        var tapToClick = true
        var twoFingerScroll = true
        /// The page follows the fingers (natural scrolling, resolved: the Mac's own setting when the profile says so).
        var natural = true

        init(speed: Double = 1.0, tapToClick: Bool = true, twoFingerScroll: Bool = true, natural: Bool = true) {
            self.speed = speed
            self.tapToClick = tapToClick
            self.twoFingerScroll = twoFingerScroll
            self.natural = natural
        }

        init(_ settings: TouchSettings, macNatural: Bool) {
            self.init(speed: settings.speed.gain, tapToClick: settings.tapToClick, twoFingerScroll: settings.twoFingerScroll,
                      natural: settings.isNatural(macNatural: macNatural))
        }
    }

    var config: Config

    private struct Finger {
        var id: Int
        var x: Int
        var y: Int
        var landedAt: UInt64
        var lastAt: UInt64
        var travel = 0.0
        /// The finger's speed in counts a second, smoothed.
        var speed = 0.0
        /// The finger has travelled past the slop: the pointer follows it.
        var open = false
    }

    private enum Axis { case undecided, free, horizontal, vertical }

    private var fingers: [Finger] = []
    private var clickWas = false
    private var clickOwned = false
    private var held: MouseButton?
    // The sequence: from the first finger down to the last up.
    private var start: UInt64 = 0
    private var maxFingers = 0
    private var clicked = false
    private var judged = false                       // the first lift of the touch was judged for a tap (made or not)
    private var locked = false                       // a tap was made or a scroll happened: the pointer waits for every finger to lift
    private var firstLand: UInt64 = 0
    private var secondLand: UInt64?
    // The scroll.
    private var scrolling = false
    private var scrollTravelX = 0.0, scrollTravelY = 0.0
    private var axis = Axis.undecided

    init(config: Config = Config()) { self.config = config }

    /// No finger is down and nothing is held: a new touch may take new settings.
    var isIdle: Bool { fingers.isEmpty && held == nil && !scrolling && !clickWas }

    /// The fingers on the pad now.
    var fingerCount: Int { fingers.count }

    // MARK: A sample

    /// What `s`, which came at `t`, makes of the touch. `clickIsTrackpad`: when the pad is pressed, the click is a trackpad's (the half it is on
    /// has no pick of its own); the click's half is decided at its down edge and stays so until it is let go.
    mutating func step(_ s: TouchSample, atNs t: UInt64, clickIsTrackpad: Bool) -> [TrackpadEvent] {
        var out: [TrackpadEvent] = []
        let before = fingers.count

        // 1. Which fingers are the ones that were there (by contact id), which landed, which lifted.
        var current: [TouchFinger] = []
        if s.first.down { current.append(s.first) }
        if s.second.down { current.append(s.second) }
        var moves: [(index: Int, dx: Double, dy: Double)] = []
        var kept: [Finger] = []
        var lifted: [Finger] = []
        for f in fingers {
            guard let c = current.first(where: { $0.id == f.id }) else { lifted.append(f); continue }
            var g = f
            let dx = Double(c.x - f.x), dy = Double(c.y - f.y)
            let distance = hypot(dx, dy)
            g.x = c.x; g.y = c.y
            g.travel += distance
            let dt = t &- f.lastAt
            if dt > TrackpadTuning.speedIdleNs {
                g.speed = 0
            } else if dt > 0 {
                let v = distance / (Double(dt) / 1e9)
                g.speed += (1 - exp(-Double(dt) / TrackpadTuning.speedSmoothingNs)) * (v - g.speed)
            }
            g.lastAt = t
            if !g.open, g.travel > TrackpadTuning.slopCounts { g.open = true }
            kept.append(g)
            moves.append((kept.count - 1, dx, dy))
        }
        for c in current where !kept.contains(where: { $0.id == c.id }) {
            kept.append(Finger(id: c.id, x: c.x, y: c.y, landedAt: t, lastAt: t))
        }
        fingers = kept
        let count = fingers.count

        if before == 0, count > 0 {
            start = t; maxFingers = 0; clicked = clickWas || s.click; judged = false; locked = false; firstLand = t; secondLand = nil
            scrolling = false; scrollTravelX = 0; scrollTravelY = 0; axis = .undecided
        }
        maxFingers = max(maxFingers, count)
        if count == 2, before < 2 {
            if secondLand == nil { secondLand = t }
            scrollTravelX = 0; scrollTravelY = 0; axis = .undecided          // two fingers (again): a scroll decides its axis afresh
        }

        // 2. The pad's own click.
        if s.click, !clickWas {
            clicked = true
            if scrolling { out.append(contentsOf: endScroll()) }
            clickOwned = clickIsTrackpad
            if clickOwned {
                let button: MouseButton = count >= 2 ? .right : .left
                held = button
                out.append(.button(button, down: true))
            }
        } else if !s.click, clickWas {
            if let b = held { out.append(.button(b, down: false)); held = nil }
            clickOwned = false
        }
        clickWas = s.click

        // 3. A lift: a tap, or the end of a scroll.
        if !lifted.isEmpty {
            if scrolling, count < 2 { out.append(contentsOf: endScroll()); locked = true }
            if !judged { out.append(contentsOf: judgeTap(lifted: lifted, before: before, atNs: t)) }
        }

        // 4. Movement: two fingers scroll (once they have travelled), else the pointer follows a finger, unless the touch is locked.
        if count > 0, !moves.isEmpty {
            if scrolling || (count == 2 && config.twoFingerScroll && !clicked) {
                out.append(contentsOf: scroll(moves))
            } else if !locked {
                out.append(contentsOf: pointer(moves))
            }
        }

        if count == 0 { endSequence() }
        return out
    }

    /// Everything let go: the held click comes up and a scroll ends. For a mode or setting that changed, the pad that stopped being driven, the
    /// readers going away.
    mutating func reset() -> [TrackpadEvent] {
        var out: [TrackpadEvent] = []
        if let b = held { out.append(.button(b, down: false)) }
        if scrolling { out.append(contentsOf: endScroll()) }
        held = nil
        clickOwned = false
        clickWas = false
        fingers = []
        endSequence()
        return out
    }

    private mutating func endSequence() {
        maxFingers = 0
        clicked = false
        judged = false
        locked = false
        secondLand = nil
        scrolling = false
        scrollTravelX = 0; scrollTravelY = 0
        axis = .undecided
    }

    // MARK: Taps

    /// The first lift of a touch is judged: one finger that lifts is a tap if it was light, short and still; two fingers' first lift is a two-finger
    /// tap on the same terms. Whatever it was, the touch is judged once (`judged`); a tap that was made leaves the pointer locked.
    private mutating func judgeTap(lifted: [Finger], before: Int, atNs t: UInt64) -> [TrackpadEvent] {
        let travel = (fingers + lifted).map(\.travel).max() ?? 0
        let light = config.tapToClick && !clicked && travel <= TrackpadTuning.tapMaxTravel
        if maxFingers == 1, fingers.isEmpty {
            judged = true
            return light && t &- start <= TrackpadTuning.tapMaxNs ? [.tap(.left)] : []
        }
        if maxFingers >= 2, before == 2 {
            judged = true
            let together = secondLand.map { $0 &- firstLand <= TrackpadTuning.twoFingerLandGapNs } ?? false
            guard light, together, t &- start <= TrackpadTuning.twoFingerTapMaxNs else { return [] }
            locked = true
            return [.tap(.right)]
        }
        return []
    }

    // MARK: Movement and scroll

    private func pointer(_ moves: [(index: Int, dx: Double, dy: Double)]) -> [TrackpadEvent] {
        // The pointer follows the one finger that moved most (the only one, in the common case), once it is past the slop.
        guard let lead = moves.max(by: { hypot($0.dx, $0.dy) < hypot($1.dx, $1.dy) }), fingers[lead.index].open else { return [] }
        let f = fingers[lead.index]
        if lead.dx == 0, lead.dy == 0 { return [] }
        let boost = 1 + min(f.speed / TrackpadTuning.accelerationRef, TrackpadTuning.accelerationMax)
        let gain = TrackpadTuning.pixelsPerCount * config.speed * boost
        return [.move(dx: lead.dx * gain, dy: lead.dy * gain)]
    }

    private mutating func scroll(_ moves: [(index: Int, dx: Double, dy: Double)]) -> [TrackpadEvent] {
        // The mean of the two fingers' travel in this sample (a finger that has just landed has none).
        let dx = moves.reduce(0.0) { $0 + $1.dx } / 2, dy = moves.reduce(0.0) { $0 + $1.dy } / 2
        guard dx != 0 || dy != 0 else { return [] }
        let sign = config.natural ? 1.0 : -1.0
        let k = TrackpadTuning.scrollPixelsPerCount * sign
        if !scrolling {
            scrollTravelX += dx; scrollTravelY += dy
            let travelled = hypot(scrollTravelX, scrollTravelY)
            guard travelled >= TrackpadTuning.scrollStartTravel else { return [] }
            let major = max(abs(scrollTravelX), abs(scrollTravelY)), minor = min(abs(scrollTravelX), abs(scrollTravelY))
            if minor == 0 || major / minor >= TrackpadTuning.scrollAxisRatio {
                axis = abs(scrollTravelX) > abs(scrollTravelY) ? .horizontal : .vertical
            } else {
                axis = .free
            }
            scrolling = true
            locked = true
            return [.scroll(dx: axis == .vertical ? 0 : scrollTravelX * k, dy: axis == .horizontal ? 0 : scrollTravelY * k, phase: .began)]
        }
        return [.scroll(dx: axis == .vertical ? 0 : dx * k, dy: axis == .horizontal ? 0 : dy * k, phase: .changed)]
    }

    private mutating func endScroll() -> [TrackpadEvent] {
        guard scrolling else { return [] }
        scrolling = false
        return [.scroll(dx: 0, dy: 0, phase: .ended)]
    }
}
