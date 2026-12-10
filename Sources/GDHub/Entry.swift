import SwiftUI   // only so GDHubApp.main() resolves; nothing here runs SwiftUI in engine mode

@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--engine") {
            EngineMain.run()            // -> Never; calls dispatchMain()
        } else if CommandLine.arguments.contains("--strip") {
            StripMain.run()             // -> Never; the strip's helper (O7h): an accessory app whose one window is the strip's panel
        } else {
            // K1b (docs/plans/omega-keys-driver-plan.md): the keys driver's command line, a launch mode of its own like --engine. It talks to the keys root
            // of GDHub's own driver; there is no activation mode of its own (DriverManager activates the one driver).
            switch KeysProbeCLI.parse(arguments: CommandLine.arguments) {
            case .notRequested: break
            case .run(let command): KeysProbeCLI.run(command)                         // -> Never
            case .usage(let text): KeysProbeCLI.printUsageAndExit(text)
            }
            GDHubApp.main()
        }
    }
}
