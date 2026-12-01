import Foundation
import CoreGraphics

/// macOS's permission to post keyboard and mouse events (Privacy & Security, Accessibility), as the app asks about it
/// (docs/plans/app-profiles-plan.md, "K"). The engine reads the same permission with `CGPreflightPostEventAccess()` and posts nothing while it
/// is missing; only the app asks the owner, and only at the moment the owner picks the first key or mouse output. Nothing here runs at launch.
enum PostEventPermission {
    /// Whether this process may post events now. Never shows anything.
    static func isAllowed() -> Bool { CGPreflightPostEventAccess() }

    /// Asks macOS: it shows its own dialog the first time (and adds GDHub to the Accessibility list). Returns whether it is already allowed.
    /// Call it from a deliberate action of the owner, never at launch.
    @discardableResult
    static func request() -> Bool { CGRequestPostEventAccess() }

    /// Privacy & Security, Accessibility in System Settings, for the button the menu and the status strip show.
    static func settingsURL() -> URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    }
}

extension PostEventPermission {
    /// Whether picking `output` should ask macOS for the permission now: the pick sends keys or the mouse and macOS has not been told it may.
    /// A pad pick, Nothing and the built-in function never ask.
    static func shouldAsk(for output: ControlOutput, allowed: Bool) -> Bool { output.isKeyboardOrMouse && !allowed }

    /// The status strip's line while a control sends keys or the mouse and macOS has not been told it may (`ControllerStatusModel`).
    static let stripText = "Keys and mouse need your OK: System Settings → Privacy & Security → Accessibility → GDHub on."
    static let stripButton = "Open Settings"
}
