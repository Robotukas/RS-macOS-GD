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
