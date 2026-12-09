import Foundation

/// Identifiers shared by the app and the engine. New log calls use `GDHubID.subsystem`, and the engine's link (the Mach
/// service, the one executable that may change the controller) takes its names from here, so a rename changes one place.
enum GDHubID {
    static let subsystem = "com.interlinked.gdhub"
    /// The app's own bundle id (the engine is the same executable): the front-app watcher never takes it for "the app in front".
    static let appBundleID = "com.interlinked.gdhub"
    /// The engine's launchd label; the plist's `MachServices` key is the same string.
    static let engineLabel = "com.interlinked.gdhub.engine"
    static let engineMachService = engineLabel
    /// The strip helper's launchd label (docs/plans/omega-plan.md, O7h): `GDHub --strip`, a client of the engine's link, no Mach service. New identifiers take the
    /// owner's new prefix.
    static let stripLabel = "com.rsugd.gdhub.strip"
    /// The strip helper's own copy of the app's executable, signed on its own with the app's identifier and team (the build makes it, `project.yml`'s post-build
    /// script). It is a copy, not the file in `Contents/MacOS`, because LaunchServices identifies a running app by its executable file: a helper running the app's
    /// own file takes the double-click on GDHub.app (the reopen event goes to the windowless helper, and GDHub appears not to open). Measured with a probe on
    /// 2026-12-09: a hard link and a symlink behave as the same file, a plain copy and a copy in `Contents/Helpers` do not.
    static let stripExecutablePath = "/Applications/GDHub.app/Contents/Helpers/GDHub Strip"
    /// The one executable that may ask the engine to change the controller (the installed app, not another copy of it).
    static let appExecutablePath = "/Applications/GDHub.app/Contents/MacOS/GDHub"
}
