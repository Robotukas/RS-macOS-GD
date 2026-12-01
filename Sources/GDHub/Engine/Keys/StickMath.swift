import Foundation
import CoreGraphics

/// The numbers of a stick that moves the pointer or presses keys, and of a trigger that presses a key (docs/plans/output-layer-plan.md 3.5;
/// app-profiles-plan.md, "K"). Pure functions: the poster and the router hold the state.
enum PointerMath {
    /// Inside this radius the stick does nothing.
    static let innerDeadZone = 0.08
    /// At most one move this often.
    static let minInterval: UInt64 = 4_000_000          // ns
    /// A tick after a stall moves the pointer by at most this much time's worth.
    static let maxStep: UInt64 = 50_000_000             // ns

    /// The fraction of the top speed at stick magnitude `m` (0...1): the dead zone taken off and the rest rescaled to 0...1 (scaled radial),
    /// then squared (curve m²).
    static func curve(_ m: Double) -> Double {
        guard m > innerDeadZone else { return 0 }
        let scaled = (min(m, 1) - innerDeadZone) / (1 - innerDeadZone)
        return scaled * scaled
    }

    /// The part of a pixel not yet moved, per axis.
    struct Carry: Equatable {
        var x = 0.0, y = 0.0
    }

    /// The whole pixels to move for a stick at (`x`, `y`) (each -1...1, y down) held for `seconds`, with the fraction left over carried to
    /// the next call. A stick inside the dead zone moves nothing and clears the carry.
    static func step(x: Double, y: Double, speed: PointerSpeed, seconds: Double, carry: inout Carry) -> (dx: Int, dy: Int) {
        let m = hypot(x, y)
        guard m > innerDeadZone else { carry = Carry(); return (0, 0) }
        let pixels = curve(m) * speed.pixelsPerSecond * seconds
        let px = x / m * pixels + carry.x
        let py = y / m * pixels + carry.y
        let dx = Int(px.rounded(.towardZero)), dy = Int(py.rounded(.towardZero))
        carry = Carry(x: px - Double(dx), y: py - Double(dy))
        return (dx, dy)
    }
}

/// The union of the displays: where the pointer may be.
enum DisplayUnion {
    /// `point` if a display holds it, else the nearest point of the nearest display (the pointer never leaves the screens). With no display
    /// known the point is returned as it is.
    static func clamp(_ point: CGPoint, to rects: [CGRect]) -> CGPoint {
        guard !rects.isEmpty else { return point }
        var best = point
        var bestDistance = Double.infinity
        for r in rects where r.width > 0 && r.height > 0 {
            // The last pixel of a display is `max - 1`: a point on the far edge belongs to the next display.
            let nearest = CGPoint(x: min(max(point.x, r.minX), r.maxX - 1), y: min(max(point.y, r.minY), r.maxY - 1))
            if nearest == point { return point }
            let d = hypot(Double(nearest.x - point.x), Double(nearest.y - point.y))
            if d < bestDistance { bestDistance = d; best = nearest }
        }
        return best
    }
}

/// A stick pressing four keys, in eight directions.
enum StickKeysMath {
    /// Inside this radius no key is down.
    static let deadZone = 0.15
    /// A direction goes down when the stick, with the dead zone taken off and the rest rescaled to 0...1, reaches this far along it.
    static let press = 0.35
    /// ... and comes up again below this (a little under `press`, so a stick at the threshold does not chatter).
    static let release = 0.32

    struct Directions: Equatable {
        var up = false, left = false, down = false, right = false
        var any: Bool { up || left || down || right }
    }

    /// The directions down for a stick at (`x`, `y`) (each -1...1, y down), given the ones that were down.
    static func directions(x: Double, y: Double, was: Directions) -> Directions {
        let m = hypot(x, y)
        guard m > deadZone else { return Directions() }
        let scaled = (min(m, 1) - deadZone) / (1 - deadZone)
        let cx = x / m * scaled, cy = y / m * scaled
        func gate(_ c: Double, _ wasDown: Bool) -> Bool { wasDown ? c >= release : c >= press }
        return Directions(up: gate(-cy, was.up), left: gate(-cx, was.left), down: gate(cy, was.down), right: gate(cx, was.right))
    }
}

/// A trigger pressing a key or a button: down when pulled past half, up again below 0.45.
enum TriggerGate {
    static let press = 0.5
    static let release = 0.45

    static func isDown(_ value: Double, was: Bool) -> Bool { was ? value >= release : value >= press }
}
