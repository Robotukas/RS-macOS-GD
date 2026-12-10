import Foundation
import SystemExtensions
import os

/// K1 only (docs/plans/omega-keys-driver-plan.md, deleted after K1): `GDHub --dev-keys-probe-dext activate|deactivate` submits an activation or
/// a deactivation request for the throwaway keys probe dext `com.interlinked.gdhub.KeysProbe`. The same shape as the Envision's T0 probe requester.
///
/// It is a launch mode like `--engine`: `Entry.main` branches here before any SwiftUI or AppKit object exists, so no GUI, no engine and no
/// `DriverManager` are created, and the delegate below is this type's own. `DriverManager`'s delegate never sees these requests, and its own
/// driver (`com.interlinked.gdhub.VirtualHID`) is never named. Exit status: 0 completed, 1 failed, 2 timed out, 3 completes after a reboot, 64 usage.
final class KeysProbeExtensionRequester: NSObject, OSSystemExtensionRequestDelegate {
    enum Mode: String, Equatable { case activate, deactivate }

    enum Parse: Equatable {
        case notRequested                 // no `--dev-keys-probe-dext`: the normal launch paths go on
        case run(Mode)
        case usage(String)
    }

    static let flag = "--dev-keys-probe-dext"
    static let extensionID = KeysProbeProtocol.extensionID
    static let timeout: TimeInterval = 5 * 60            // long enough to approve in System Settings
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "keysprobe")
    private static var current: KeysProbeExtensionRequester?  // strong reference for the process lifetime (the manager keeps the delegate weakly)

    static func parse(arguments: [String]) -> Parse {
        guard let i = arguments.firstIndex(of: flag) else { return .notRequested }
        guard i + 1 < arguments.count, let mode = Mode(rawValue: arguments[i + 1]) else {
            return .usage("usage: GDHub \(flag) activate|deactivate")
        }
        return .run(mode)
    }

    let mode: Mode
    private var timeoutTimer: DispatchSourceTimer?

    init(mode: Mode) { self.mode = mode }

    /// Never returns: submits the request and runs the main queue until a delegate callback or the timeout exits.
    static func run(_ mode: Mode) -> Never {
        let r = KeysProbeExtensionRequester(mode: mode)
        current = r
        r.start()
        dispatchMain()
    }

    static func printUsageAndExit(_ text: String) -> Never {
        FileHandle.standardError.write(Data((text + "\n").utf8))
        exit(64)
    }

    /// Prints to stdout (flushed, so a pipe sees it at once) and writes the same line to the unified log.
    private func say(_ text: String) {
        fputs("keys probe: \(text)\n", stdout)
        fflush(stdout)
        Self.log.info("keys probe: \(text, privacy: .public)")
    }

    private func finish(_ status: Int32, _ text: String) -> Never {
        say(text)
        exit(status)
    }

    private func start() {
        say("\(mode.rawValue) request for \(Self.extensionID) (timeout \(Int(Self.timeout)) s; approve in System Settings > General > Login Items & Extensions > Driver Extensions if asked)")
        let request: OSSystemExtensionRequest
        switch mode {
        case .activate:
            request = .activationRequest(forExtensionWithIdentifier: Self.extensionID, queue: .main)
        case .deactivate:
            request = .deactivationRequest(forExtensionWithIdentifier: Self.extensionID, queue: .main)
        }
        request.delegate = self
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.timeout)
        timer.setEventHandler { [weak self] in
            self?.finish(2, "timed out after \(Int(Self.timeout)) s without a result")
        }
        timer.resume()
        timeoutTimer = timer
        OSSystemExtensionManager.shared.submitRequest(request)
        say("request submitted")
    }

    /// OSSystemExtensionError codes the dext work has met (the same wording as `DriverManager.describe`, which is main-actor bound).
    static func describe(_ ns: NSError) -> String {
        guard ns.domain == OSSystemExtensionErrorDomain else { return ns.localizedDescription }
        switch ns.code {
        case 2: return "App lacks System Extension entitlement"
        case 3: return "Run from /Applications"
        case 4: return "Dext not embedded (was the app built with --probe?)"
        case 7: return "Dext not recognised (CFBundlePackageType must be DEXT)"
        case 8: return "Signature/profile mismatch"
        case 9: return "Validation failed (entitlements vs profile, or CFBundlePackageType)"
        default: return ns.localizedDescription
        }
    }

    // MARK: OSSystemExtensionRequestDelegate

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        say("replacing \(existing.bundleVersion) -> \(ext.bundleVersion)")
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        say("needs user approval: open System Settings > General > Login Items & Extensions > Driver Extensions and allow it")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        switch result {
        case .completed:
            finish(0, "\(mode.rawValue) finished: completed")
        case .willCompleteAfterReboot:
            finish(3, "\(mode.rawValue) finished: will complete after reboot")
        @unknown default:
            finish(1, "\(mode.rawValue) finished with unknown result \(result.rawValue)")
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let ns = error as NSError
        finish(1, "\(mode.rawValue) failed: domain=\(ns.domain) code=\(ns.code) \(Self.describe(ns))")
    }
}
