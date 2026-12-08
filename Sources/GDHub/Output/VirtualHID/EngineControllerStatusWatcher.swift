import Foundation
import os

/// GUI side of the engine's controller status file (C2): tells the app when the engine wrote a new `EngineControllerStatus`.
/// Modelled on `TapStatusWatcher`: a kqueue watch on the `state` directory (the engine replaces the file by an atomic rename,
/// so the file itself would go deaf), a short debounce, one small read on `queue`. `refresh()` reads once on demand (the
/// existing 5 s engine refresh calls it, which also covers an event lost while the directory did not exist yet).
final class EngineControllerStatusWatcher: @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "vhid")
    private let store: EngineControllerStatusStore
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    private let onReport: (EngineControllerStatus?) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var last: EngineControllerStatus??               // nil: nothing delivered yet

    init(store: EngineControllerStatusStore = .standard,
         queue: DispatchQueue = DispatchQueue(label: "com.interlinked.gdhub.ctlstatus-watch", qos: .utility),
         debounce: TimeInterval = 0.03, onReport: @escaping (EngineControllerStatus?) -> Void) {
        self.store = store
        self.queue = queue
        self.debounce = debounce
        self.onReport = onReport
    }

    deinit { source?.cancel() }

    @discardableResult
    func start() -> Bool {
        let dir = store.url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else {
            Self.log.error("controller status watcher: cannot open \(dir.path, privacy: .public)")
            return false
        }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
        s.setEventHandler { [weak self] in self?.changed() }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
        refresh()
        return true
    }

    func stop() { source?.cancel(); source = nil; pending?.cancel() }

    /// Reads now (on `queue`) and delivers the report if it differs from the last one delivered.
    func refresh() { queue.async { [weak self] in self?.deliver() } }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.deliver() }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func deliver() {
        let r = store.read()
        if let last, last == r { return }
        last = .some(r)
        onReport(r)
    }
}

/// The Driver menu's one line about the engine's link and interface 4, as a pure function of what the GUI knows. Plain words,
/// one line; the details are in the log and in the file.
enum EngineControllerStatusMenu {
    /// "Game pad driven by: SCUF Omega (App)" when the report says a controller other than the Envision drives the pad (the engine posts the
    /// pad itself then; the driver's tap is never offered that controller's mapping); nil while the Envision drives, nobody does, or the engine
    /// reads no other controller.
    static func gamePadDrivenBy(report: EngineControllerStatus?) -> String? {
        guard let d = report?.devices?.first(where: { $0.driving && $0.id != DeviceRegistry.envisionID }) else { return nil }
        let name = DeviceRegistry.all.first { $0.id == d.id }?.displayName ?? d.id
        return "Game pad driven by: \(name) (App)"
    }

    /// "Game pad: DualSense (PlayStation), for the SCUF Omega" while the pad shows the identity of the controller that drives it (docs/plans/
    /// ps-pad-identity-plan.md, PS5a); nil with the Envision alone, while a trial or a hand-published identity runs, and with no pad.
    static func gamePadIdentity(report: EngineControllerStatus?) -> String? {
        guard let r = report, let id = r.padIdentity, let device = r.padIdentityDevice else { return nil }
        let pad = PadIdentity.named(id)?.menuName ?? id
        let name = DeviceRegistry.all.first { $0.id == device }?.displayName ?? device
        return "Game pad: \(pad), for the \(name)"
    }

    /// - Parameters:
    ///   - mode: only `.engine` has an engine to ask.
    ///   - engineRunningPid: the pid launchd reports for the running engine, nil when it is not running.
    ///   - report: the engine's last file (nil when there is none or it could not be read).
    static func text(mode: GUIMode, engineRunningPid: Int32?, report: EngineControllerStatus?) -> String {
        guard mode == .engine else { return "Controller link: no background engine" }
        guard let pid = engineRunningPid else { return "Controller link: engine not running" }
        guard let r = report, r.pid == pid else { return "Controller link: waiting for the engine" }
        let link = r.linkUp ? "link up" : "link down"
        let i = r.interfaceFour
        let reader: String
        switch i.phase {
        case .notStarted: reader = "interface 4 not started"
        case .searching: reader = "interface 4: receiver not found"
        case .open: reader = "interface 4 open, \(i.totalReports) reports"
        case .openFailed: reader = "interface 4 refused: \(i.openResultText ?? "open failed")"
        case .removed: reader = "interface 4: receiver removed"
        case .stopped: reader = "interface 4 stopped"
        }
        return "Controller link: \(link), \(reader)"
    }
}
