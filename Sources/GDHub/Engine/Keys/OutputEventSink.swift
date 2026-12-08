import Foundation
import CoreGraphics

/// What the poster needs from the system to put a keyboard or mouse event into it. `CGEventSink` is the real one; the tests use a recorder
/// and never post. Every call is made on the poster's queue.
protocol OutputEventSink: AnyObject {
    /// A key goes down or up. Page 7 with a usage: key down/up with the chord's modifier flags; page 7 with no usage (modifiers alone): the
    /// modifier keys change state; page 12: the media key's system event.
    func key(_ chord: KeyChord, down: Bool)
    /// A mouse button goes down or up at the pointer's current place.
    func mouseButton(_ button: MouseButton, down: Bool)
    /// The pointer moves to `location` by (`dx`, `dy`) (always set, also when the location was clamped). `dragging` is the button held, whose
    /// drag event it then is.
    func movePointer(to location: CGPoint, dx: Int, dy: Int, dragging: MouseButton?)
    /// The wheel turns `lines` lines; positive is up.
    func scroll(lines: Int)
    /// A smooth scroll (the touchpad as a trackpad, docs/plans/omega-plan.md O7d): the page moves by (`contentDX`, `contentDY`) pixels, positive
    /// right and down, in the `phase` of the gesture. A sink that cannot post it does nothing (the default).
    func scroll(contentDX: Int, contentDY: Int, phase: ScrollPhase)
    /// Where the pointer is now.
    func pointerLocation() -> CGPoint
    /// The displays' rectangles, in the same coordinates (top-left origin).
    func displayBounds() -> [CGRect]
}

extension OutputEventSink {
    func scroll(contentDX: Int, contentDY: Int, phase: ScrollPhase) {}
}

/// The system's answer to "may this process post keyboard and mouse events" (`CGPreflightPostEventAccess`). Never asks the owner.
protocol PostEventAccessChecking: AnyObject {
    func isAllowed() -> Bool
}

final class SystemPostEventAccess: PostEventAccessChecking {
    func isAllowed() -> Bool { CGPreflightPostEventAccess() }
}

/// The tag every event GDHub posts carries in `kCGEventSourceUserData` ('GDHU'), so a tap (GDHub's own, or another tool's) can tell them from a
/// real keyboard's.
enum OutputEventTag {
    static let userData: Int64 = 0x4744_4855
}

/// The way a key or mouse output goes out: as an event macOS posts (`CGEventSink`; needs its permission), or through the driver's own keyboard
/// and mouse (`DriverHIDSink`; needs none). The journal and every held output carry the way they went down on.
enum OutputRoute: String, Codable, Sendable {
    case events, driver
}
