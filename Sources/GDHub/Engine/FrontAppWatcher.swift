import Foundation
import CoreGraphics
import CoreFoundation
import Darwin

/// The window list, behind a protocol so a test can say who is in front without a screen.
protocol WindowListing: AnyObject {
    /// The process id that owns the front-most ordinary window (layer 0); nil when there is none.
    func frontWindowOwner() -> Int32?
}

/// Turns a process id into the app it is.
protocol FrontAppResolving: AnyObject {
    func app(forPID pid: Int32) -> FrontApp?
}

/// The real window list: `CGWindowListCopyWindowInfo` for the windows on screen, front to back, desktop elements left out. It opens a connection
/// to the WindowServer, needs no Screen Recording permission for an owner's pid and layer, and was measured at about 1 ms a call with no
/// RunningBoard tracking (docs/plans/app-profiles-plan.md, "K", measured 2026-12-01).
final class CGWindowListing: WindowListing {
    func frontWindowOwner() -> Int32? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for window in list {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            return pid
        }
        return nil
    }
}

/// The real resolver: `proc_pidpath`, then the enclosing `.app` bundle and its identifier (CoreFoundation only: no AppKit, no `NSWorkspace`).
/// The last answer is kept, so a second that finds the same process costs nothing. Used on one queue.
final class ProcessFrontAppResolver: FrontAppResolving {
    private var last: (pid: Int32, app: FrontApp?)?

    func app(forPID pid: Int32) -> FrontApp? {
        if let last, last.pid == pid, last.app != nil { return last.app }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let app = Self.app(forExecutablePath: String(cString: buffer))
        last = (pid, app)
        return app
    }

    /// The app an executable belongs to: inside an `.app` folder (the innermost one), that bundle's identifier, path and display name; a program
    /// that is not in a bundle has no identifier, its own path and file name.
    static func app(forExecutablePath path: String) -> FrontApp {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let i = parts.lastIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else {
            return FrontApp(bundleID: nil, path: path, name: parts.last.map(String.init))
        }
        let bundlePath = "/" + parts[...i].joined(separator: "/")
        var name = String(parts[i].dropLast(4))
        var bundleID: String?
        if let bundle = CFBundleCreate(kCFAllocatorDefault, URL(fileURLWithPath: bundlePath, isDirectory: true) as CFURL) {
            bundleID = CFBundleGetIdentifier(bundle) as String?
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let value = CFBundleGetValueForInfoDictionaryKey(bundle, key as CFString) as? String, !value.isEmpty { name = value; break }
            }
        }
        return FrontApp(bundleID: bundleID, path: bundlePath, name: name)
    }
}

/// Says which app is in front, once a second, on its own utility queue (never the pad's): the first ordinary window's owner, resolved to an
/// app. A change is reported only when the app is another one. GDHub itself is never reported (it is in front while the owner edits, and must
/// not switch anything), and neither is a second with no answer: the app last reported stays "in front" then.
/// docs/plans/app-profiles-plan.md, "P4: the app in front, from the engine", source (1).
final class FrontAppWatcher: @unchecked Sendable {
    static let interval: TimeInterval = 1

    private let listing: WindowListing
    private let resolver: FrontAppResolving
    private let queue: DispatchQueue
    private let interval: TimeInterval
    private let isSelf: (FrontApp) -> Bool
    private var timer: DispatchSourceTimer?
    /// The app last reported (queue-confined).
    private var current: FrontApp?
    /// Whether GDHub itself is the app in front, as of the last look that had an answer (queue-confined).
    private var selfFront = false
    /// Called on `queue`.
    var onChange: ((FrontApp) -> Void)?
    /// Called on `queue` when GDHub comes to the front (true) or another app does (false). `onChange` never reports GDHub; keys and mouse use this
    /// to send nothing while the owner is in GDHub's own window (docs/plans/app-profiles-plan.md, "K"). The first look that finds GDHub in front
    /// reports it too; one that finds another app reports nothing until GDHub has been in front.
    var onSelfFrontChange: ((Bool) -> Void)?

    /// - Parameter queue: serial; the timer and every call run on it.
    init(listing: WindowListing = CGWindowListing(), resolver: FrontAppResolving = ProcessFrontAppResolver(), queue: DispatchQueue,
         interval: TimeInterval = FrontAppWatcher.interval, isSelf: @escaping (FrontApp) -> Bool = FrontAppWatcher.isGDHub) {
        self.listing = listing
        self.resolver = resolver
        self.queue = queue
        self.interval = interval
        self.isSelf = isSelf
    }

    /// GDHub's own app (the engine is the same executable): by its bundle id.
    static func isGDHub(_ app: FrontApp) -> Bool { app.bundleID == GDHubID.appBundleID }

    /// Starts the timer; the first look is at once. Any thread.
    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume()
            timer = t
        }
    }

    /// Any thread.
    func stop() {
        queue.async { [self] in timer?.cancel(); timer = nil }
    }

    /// One look. On `queue` (the timer's; a test calls it through `queue.sync`).
    func poll() {
        guard let pid = listing.frontWindowOwner(), let app = resolver.app(forPID: pid) else { return }
        let mine = isSelf(app)
        if mine != selfFront { selfFront = mine; onSelfFrontChange?(mine) }
        guard !mine, app != current else { return }
        current = app
        onChange?(app)
    }
}
