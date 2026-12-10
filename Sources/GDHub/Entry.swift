import SwiftUI   // only so GDHubApp.main() resolves; nothing here runs SwiftUI in engine mode

@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--engine") {
            EngineMain.run()            // -> Never; calls dispatchMain()
        } else if CommandLine.arguments.contains("--strip") {
            StripMain.run()             // -> Never; the strip's helper (O7h): an accessory app whose one window is the strip's panel
        } else {
            // K1 (docs/plans/omega-keys-driver-plan.md, deleted after K1): the keys probe's two launch modes of their own, like --engine.
            switch KeysProbeExtensionRequester.parse(arguments: CommandLine.arguments) {
            case .notRequested: break
            case .run(let mode): KeysProbeExtensionRequester.run(mode)               // -> Never
            case .usage(let text): KeysProbeExtensionRequester.printUsageAndExit(text)
            }
            switch KeysProbeCLI.parse(arguments: CommandLine.arguments) {
            case .notRequested: break
            case .run(let command): KeysProbeCLI.run(command)                         // -> Never
            case .usage(let text): KeysProbeCLI.printUsageAndExit(text)
            }
            GDHubApp.main()
        }
    }
}
