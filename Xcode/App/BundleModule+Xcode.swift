import Foundation

// Xcode-only shim. SwiftPM synthesises `Bundle.module` for the executable target; the Xcode app
// target compiles Sources/GDHub directly and copies Sources/GDHub/Resources flat into
// Contents/Resources, which is `Bundle.main`.
//
// The strip helper (`GDHub Strip`, docs/plans/omega-plan.md O7h) is a copy of the app's executable in Contents/Helpers: there `Bundle.main` is the Helpers
// folder (no Info.plist, no resources), so the resources are the enclosing app's.
extension Bundle {
    static var module: Bundle { resourceBundle }

    private static let resourceBundle: Bundle = {
        let main = Bundle.main
        let helpers = main.bundleURL
        let contents = helpers.deletingLastPathComponent()
        if main.bundleIdentifier == nil, helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
           let app = Bundle(url: contents.deletingLastPathComponent()) {
            return app
        }
        return main
    }()
}
