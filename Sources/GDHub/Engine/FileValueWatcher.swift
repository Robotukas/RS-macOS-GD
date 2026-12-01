import Foundation
import os

/// Live reload of one value kept in a file (plan §7 of the engine, and the profiles file of docs/plans/app-profiles-plan.md). The stores write
/// `.atomic`, which renames a new inode into place, so a watch on the file would go deaf after the first save: this watches the file's
/// directory. On an event it waits `debounce`, loads the file on `queue` (never on the pad's queue: file I/O stays off the hot path) and hands
/// over a value that differs from the last one delivered. `MappingWatcher` and the profiles watcher are the two uses.
final class FileValueWatcher<Value: Equatable>: @unchecked Sendable {
    private static var log: Logger { Logger(subsystem: GDHubID.subsystem, category: "engine") }
    private let name: String
    private let directory: URL
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    /// Nil when there is no file (nothing to deliver); throws when it cannot be read (the last good value stays in force).
    private let load: () throws -> Value?
    private let onValue: (Value) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var last: Value?

    init(name: String, directory: URL, initial: Value?, queue: DispatchQueue, debounce: TimeInterval = 0.05,
         load: @escaping () throws -> Value?, onValue: @escaping (Value) -> Void) {
        self.name = name
        self.directory = directory
        self.last = initial
        self.queue = queue
        self.debounce = debounce
        self.load = load
        self.onValue = onValue
    }

    deinit { source?.cancel() }

    @discardableResult
    func start() -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else {
            Self.log.error("\(self.name, privacy: .public) watcher: cannot open \(self.directory.path, privacy: .public)")
            return false
        }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
        s.setEventHandler { [weak self] in self?.changed() }
        s.setCancelHandler { close(fd) }
        s.resume()
        queue.async { [self] in source = s }       // `source` is touched on the queue only; a stop() queued later sees it
        return true
    }

    /// Safe from any thread: the cancel runs on the watcher's own queue, where `source` and `pending` live.
    func stop() { queue.async { [self] in source?.cancel(); source = nil; pending?.cancel(); pending = nil } }

    /// On `queue`.
    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func reload() {
        let value: Value
        do {
            guard let v = try load() else { return }
            value = v
        } catch {
            // Keep the last good value in force; the next good write delivers.
            Self.log.error("\(self.name, privacy: .public) file changed but cannot be read (\(String(describing: error), privacy: .public)); keeping the last good one")
            return
        }
        guard value != last else {
            // By design: a rewrite of identical content (however the bytes were written) changes nothing and is not reported at the default
            // log level. Debug level, so a check with `log stream --level debug` can see it happened.
            Self.log.debug("\(self.name, privacy: .public) file changed, content identical: nothing to reload")
            return
        }
        last = value
        onValue(value)
    }
}

/// The profiles file's watcher: the same mechanism as `MappingWatcher`, for `ProfilesFile`.
typealias ProfilesWatcher = FileValueWatcher<ProfilesFile>

extension FileValueWatcher where Value == ProfilesFile {
    convenience init(store: ProfilesStore, initial: ProfilesFile?, queue: DispatchQueue, debounce: TimeInterval = 0.05,
                     onProfiles: @escaping (ProfilesFile) -> Void) {
        self.init(name: "profiles", directory: store.url.deletingLastPathComponent(), initial: initial, queue: queue, debounce: debounce,
                  load: { try store.loadStrict() }, onValue: onProfiles)
    }
}
