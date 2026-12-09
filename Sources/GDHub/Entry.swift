import SwiftUI   // only so GDHubApp.main() resolves; nothing here runs SwiftUI in engine mode

@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--engine") {
            EngineMain.run()            // -> Never; calls dispatchMain()
        } else if CommandLine.arguments.contains("--strip") {
            StripMain.run()             // -> Never; the strip's helper (O7h): an accessory app whose one window is the strip's panel
        } else {
            GDHubApp.main()
        }
    }
}
