import Foundation
import os

/// How this GUI process relates to the pad (engine-agent-plan §2).
enum GUIMode: Equatable {
    case engine         // the launchd engine owns the dext; this GUI shows status and never says hello
    case displayOnly    // the agent is installed but this is another copy of the app: read-only, no launchctl at all
    case inApp          // no agent: today's code path, this process owns the dext
}

/// What `launchctl print gui/<uid>/<label>` says about the engine job.
struct AgentStatus: Equatable {
    var loaded = false
    var state: String?          // "running", "not running", "SIGTERMed", …
    var pid: Int32?
    var lastExit: String?       // "0", "(never exited)", "9: …"
    var spawnType: String?      // "interactive (4)"

    var isRunning: Bool { loaded && state == "running" }

    /// The Driver menu's status line.
    var menuText: String {
        guard loaded else { return "Engine: installed but not loaded" }
        if isRunning { return "Engine: running (pid \(pid.map(String.init) ?? "?"), launchd)" }
        return "Engine: loaded, not running (last exit \(lastExit ?? "?"))"
    }

    /// Parses `launchctl print` output. Only top-level keys (exactly one leading tab) count: nested blocks such as
    /// `environment = {` carry their own `state` and `pid` words.
    static func parse(_ output: String, rc: Int32) -> AgentStatus {
        var s = AgentStatus()
        guard rc == 0 else { return s }
        s.loaded = true
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t"), let eq = line.range(of: " = ") else { continue }
            let key = line[line.index(after: line.startIndex)..<eq.lowerBound]
            let value = String(line[eq.upperBound...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "state": s.state = value
            case "pid": s.pid = Int32(value)
            case "last exit code": s.lastExit = value
            case "spawn type": s.spawnType = value
            default: break
            }
        }
        return s
    }
}

/// Everything `EngineAgent` does to the outside world; tests script it.
protocol AgentShell: AnyObject {
    /// Runs `/bin/launchctl` with `args`; returns the exit code and stdout.
    func launchctl(_ args: [String]) -> (rc: Int32, out: String)
    /// `pkill -9 -f` on the engine's command line.
    func killEngine()
    /// True when a process with the engine's command line exists.
    func engineProcessExists() -> Bool
    func sleep(_ seconds: Double)
    func remove(_ url: URL)
    /// Copies the plist at `source` to `destination` (making its folder), replacing what is there. True when it is in place.
    func install(_ source: URL, to destination: URL) -> Bool
}

extension AgentShell {
    func install(_ source: URL, to destination: URL) -> Bool { false }
}

final class SystemShell: AgentShell {
    func launchctl(_ args: [String]) -> (rc: Int32, out: String) { run("/bin/launchctl", args) }
    func killEngine() { _ = run("/usr/bin/pkill", ["-9", "-f", EngineAgent.processPattern]) }
    func engineProcessExists() -> Bool { run("/usr/bin/pgrep", ["-f", EngineAgent.processPattern]).rc == 0 }
    func sleep(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
    func install(_ source: URL, to destination: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.copyItem(at: source, to: destination)
            return true
        } catch { return false }
    }

    private func run(_ path: String, _ args: [String]) -> (rc: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Controls the engine's launchd job from the GUI (GUI-only, not MainActor). Every operation must run on `queue`, the
/// one serial queue, so a launch-time `ensureLoaded` and a driver update's bootout can never interleave.
final class EngineAgent: @unchecked Sendable {
    static let label = GDHubID.engineLabel
    static let appPath = "/Applications/GDHub.app"
    static let processPattern = "/Applications/GDHub.app/Contents/MacOS/GDHub --engine"
    /// The plist's `ExitTimeOut` (seconds launchd waits after SIGTERM before it kills the engine): the engine restores the controller
    /// (about 4 s), clears the volume keys and destroys the pad inside it. A test pins the plist to this number.
    static let exitTimeOut = 10
    /// How long a bootout waits for launchd to let go of the job: `exitTimeOut` + 1 s, in polls of 100 ms (`scripts/engine-agent.sh`
    /// `bootout_wait` has the same number).
    static let bootoutWaitPolls = (exitTimeOut + 1) * 10
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    enum EnsureAction: Equatable { case nothing, bootstrap, kickstart, bootoutThenBootstrap }

    let queue = DispatchQueue(label: "com.interlinked.gdhub.agent", qos: .utility)
    private let shell: AgentShell
    let installedPlistURL: URL
    /// The strip helper's job (O7h): installed, started and removed with the engine's. Its plist sits beside the engine's.
    let stripInstalledPlistURL: URL
    /// The plist the app carries for it (`Contents/Resources`); nil where there is none (a test, another build).
    let stripBundledPlistURL: URL?
    /// Set while a driver install/update has the engine booted out: `ensureLoaded` does nothing meanwhile. `queue` only.
    var updateInFlight = false

    init(shell: AgentShell = SystemShell(),
         installedPlistURL: URL = EngineAgent.defaultInstalledPlistURL,
         stripInstalledPlistURL: URL? = nil,
         stripBundledPlistURL: URL? = EngineAgent.defaultStripBundledPlistURL) {
        self.shell = shell
        self.installedPlistURL = installedPlistURL
        self.stripInstalledPlistURL = stripInstalledPlistURL
            ?? installedPlistURL.deletingLastPathComponent().appendingPathComponent("\(Self.stripLabel).plist")
        self.stripBundledPlistURL = stripBundledPlistURL
    }

    static let stripLabel = GDHubID.stripLabel
    static var defaultStripBundledPlistURL: URL? { Bundle.main.url(forResource: stripLabel, withExtension: "plist") }
    private var stripTarget: String { "gui/\(getuid())/\(Self.stripLabel)" }
    var isStripInstalled: Bool { FileManager.default.fileExists(atPath: stripInstalledPlistURL.path) }

    static var defaultInstalledPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var bundledPlistURL: URL? { Bundle.main.url(forResource: label, withExtension: "plist") }

    var isInstalled: Bool { FileManager.default.fileExists(atPath: installedPlistURL.path) }
    private var target: String { "gui/\(getuid())/\(Self.label)" }
    private var domain: String { "gui/\(getuid())" }

    /// Runs `work` on the agent queue.
    func perform(_ work: @escaping (EngineAgent) -> Void) { queue.async { work(self) } }

    // MARK: Pure decisions

    /// Which mode a GUI copy runs in (decided once at launch).
    static func guiMode(bundlePath: String, installed: Bool) -> GUIMode {
        guard installed else { return .inApp }
        return bundlePath == appPath ? .engine : .displayOnly
    }

    /// What `ensureLoaded` does for a given job state (plan §2).
    static func decide(_ s: AgentStatus) -> EnsureAction {
        guard s.loaded else { return .bootstrap }
        if s.state == "running" { return .nothing }
        if s.pid != nil { return .bootoutThenBootstrap }      // e.g. SIGTERMed while a bootout is still finishing
        return .kickstart                                     // loaded, not running, no process
    }

    // MARK: launchctl operations (agent queue)

    func status() -> AgentStatus {
        let r = shell.launchctl(["print", target])
        return AgentStatus.parse(r.out, rc: r.rc)
    }

    /// `bootstrap`; rc 5 or 37 retries up to 3 times 200 ms apart, and rc 5 followed by a loaded job counts as success
    /// (launchd loaded it at login in the meantime; a second bootstrap of a loaded job returns 5).
    @discardableResult
    func bootstrap() -> Bool {
        for attempt in 0...3 {
            let rc = shell.launchctl(["bootstrap", domain, installedPlistURL.path]).rc
            if rc == 0 { return true }
            if rc == 5 && status().loaded { return true }
            guard rc == 5 || rc == 37, attempt < 3 else {
                Self.log.error("launchctl bootstrap failed rc=\(rc)")
                return false
            }
            shell.sleep(0.2)
        }
        return false
    }

    /// Boots the job out and waits until launchd no longer knows it (`bootout` returns before the process has exited).
    @discardableResult
    func bootoutAndWait() -> Bool {
        _ = shell.launchctl(["bootout", target])
        if waitUnloaded(polls: Self.bootoutWaitPolls) { return true }          // ExitTimeOut + 1 = 11 s
        Self.log.error("engine still loaded 11 s after bootout: killing it")
        shell.killEngine()
        return waitUnloaded(polls: 10)
    }

    private func waitUnloaded(polls: Int) -> Bool {
        for i in 0..<polls {
            if !status().loaded { return true }
            if i < polls - 1 { shell.sleep(0.1) }
        }
        return false
    }

    func restart() { _ = shell.launchctl(["kickstart", "-k", target]) }

    /// Makes sure the job is loaded and running (no-op while a driver update has it booted out). The strip helper's job goes with it.
    func ensureLoaded() {
        guard !updateInFlight, isInstalled else { return }
        let s = status()
        switch Self.decide(s) {
        case .nothing: break
        case .bootstrap: bootstrap()
        case .kickstart: _ = shell.launchctl(["kickstart", target])
        case .bootoutThenBootstrap:
            if bootoutAndWait() { bootstrap() }
        }
        ensureStripLoaded()
    }

    // MARK: The strip helper's job (O7h)

    /// The strip helper is installed with the engine: its plist is put beside the engine's when the app carries one and it is not there (or is another), and the
    /// job is loaded when it is not. It never has the controller and needs no waiting: KeepAlive and its own throttle look after it.
    func ensureStripLoaded() {
        if let bundled = stripBundledPlistURL, !Self.samePlist(bundled, stripInstalledPlistURL) {
            if shell.install(bundled, to: stripInstalledPlistURL) {
                // A copy that changed is read afresh: unload what launchd has from the old file.
                if status(of: stripTarget).loaded { _ = shell.launchctl(["bootout", stripTarget]) }
            }
        }
        guard isStripInstalled else { return }
        if !status(of: stripTarget).loaded { bootstrapStrip() }
    }

    private func status(of target: String) -> AgentStatus {
        let r = shell.launchctl(["print", target])
        return AgentStatus.parse(r.out, rc: r.rc)
    }

    /// `bootstrap` of the strip's job, with the engine's retry rule.
    @discardableResult
    func bootstrapStrip() -> Bool {
        for attempt in 0...3 {
            let rc = shell.launchctl(["bootstrap", domain, stripInstalledPlistURL.path]).rc
            if rc == 0 { return true }
            if rc == 5 && status(of: stripTarget).loaded { return true }
            guard rc == 5 || rc == 37, attempt < 3 else {
                Self.log.error("launchctl bootstrap of the strip helper failed rc=\(rc)")
                return false
            }
            shell.sleep(0.2)
        }
        return false
    }

    /// Boots the strip helper out and waits (a few seconds at most: it holds nothing to give back) until launchd no longer knows it.
    @discardableResult
    func bootoutStrip() -> Bool {
        _ = shell.launchctl(["bootout", stripTarget])
        for i in 0..<30 {
            if !status(of: stripTarget).loaded { return true }
            if i < 29 { shell.sleep(0.1) }
        }
        return false
    }

    private static func samePlist(_ a: URL, _ b: URL) -> Bool {
        guard let x = try? Data(contentsOf: a), let y = try? Data(contentsOf: b) else { return false }
        return x == y
    }

    /// E1 fallback: true when the engine provably cannot run. Re-reads the job three times over about 5 s; if it is
    /// never running, boots it out (so a KeepAlive respawn cannot take the dext later) and confirms no engine process
    /// is left. The plist stays installed so the next launch tries the engine again.
    func fallbackCheck() -> Bool {
        for i in 0..<3 {
            if status().isRunning { return false }
            if i < 2 { shell.sleep(2.5) }
        }
        _ = bootoutAndWait()
        if shell.engineProcessExists() {
            shell.killEngine()
            shell.sleep(0.5)
            if shell.engineProcessExists() { return false }         // cannot prove it is gone: do not take the dext
        }
        return true
    }

    /// Menu item "Uninstall background engine": boot out, wait, remove the plist. The strip helper's job goes first (it is nothing without the engine, and an
    /// older build has no Contents/Helpers/GDHub Strip: its job would fail to start again and again).
    @discardableResult
    func uninstallAgent() -> Bool {
        bootoutStrip()
        shell.remove(stripInstalledPlistURL)
        let ok = bootoutAndWait()
        shell.remove(installedPlistURL)
        return ok
    }
}
