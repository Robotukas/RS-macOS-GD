import Foundation
import CoreGraphics

/// macOS's permission to post keyboard and mouse events (Privacy & Security, Device Control and Data Access; Accessibility before macOS 27), as the
/// app asks about it
/// (docs/plans/app-profiles-plan.md, "K"). The engine reads the same permission with `CGPreflightPostEventAccess()` and posts nothing while it
/// is missing; only the app asks the owner, and only at the moment the owner picks the first key or mouse output. Nothing here runs at launch.
enum PostEventPermission {
    /// Whether this process may post events now. Never shows anything.
    static func isAllowed() -> Bool { CGPreflightPostEventAccess() }

    /// Asks macOS: it shows its own dialog the first time (and adds GDHub to the list `listName` names). Returns whether it is already allowed.
    /// Call it from a deliberate action of the owner, never at launch.
    @discardableResult
    static func request() -> Bool { CGRequestPostEventAccess() }

    /// The list GDHub is turned on in, in System Settings, for the button the menu and the status strip show. On macOS 27 the same link opens
    /// Device Control and Data Access (seen on 27.0.1).
    static func settingsURL() -> URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    }
}

extension PostEventPermission {
    /// Whether picking `output` should ask macOS for the permission now: the pick sends keys or the mouse and macOS has not been told it may.
    /// A pad pick, Nothing and the built-in function never ask.
    static func shouldAsk(for output: ControlOutput, allowed: Bool) -> Bool { output.isKeyboardOrMouse && !allowed }

    /// What System Settings calls the list, under Privacy & Security, that GDHub is turned on in: macOS 27 renamed Accessibility to Device
    /// Control and Data Access (seen on 27.0.1, where there is no Accessibility row under Privacy & Security any more).
    static func listName(forMacOS major: Int) -> String { major >= 27 ? "Device Control and Data Access" : "Accessibility" }

    /// The list's name on this Mac.
    static let listName: String = PostEventPermission.listName(forMacOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)

    /// Where the switch is, the way every screen says it.
    static let settingsPath = "System Settings → Privacy & Security → \(listName)"

    /// The status strip's line while a control sends keys or the mouse and macOS has not been told it may (`ControllerStatusModel`).
    static let stripText = "Keys and mouse need your OK: \(settingsPath) → GDHub on."
    static let stripButton = "Open Settings"
}
