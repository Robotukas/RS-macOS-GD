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
    /// The one executable that may ask the engine to change the controller (the installed app, not another copy of it).
    static let appExecutablePath = "/Applications/GDHub.app/Contents/MacOS/GDHub"
}
