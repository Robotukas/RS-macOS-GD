import Foundation

/// Live mapping reload (plan §7). `MappingStore` writes `.atomic`, which renames a new inode into place, so a watch on
/// the file would go deaf after the first save: the watcher watches the directory. On an event it waits `debounce`,
/// loads the file on `queue` (never on the pad's queue: file I/O stays off the hot path) and hands over a mapping that
/// differs from the last one delivered. The mechanism is `FileValueWatcher`, which the profiles file shares.
final class MappingWatcher: @unchecked Sendable {
    private let watcher: FileValueWatcher<ControlMapping>

    init(store: MappingStore, initial: ControlMapping, queue: DispatchQueue, debounce: TimeInterval = 0.05,
         onMapping: @escaping (ControlMapping) -> Void) {
        watcher = FileValueWatcher(name: "mapping", directory: store.url.deletingLastPathComponent(), initial: initial, queue: queue,
                                   debounce: debounce,
                                   load: { FileManager.default.fileExists(atPath: store.url.path) ? try store.loadStrict() : nil },
                                   onValue: onMapping)
    }

    @discardableResult
    func start() -> Bool { watcher.start() }

    /// Safe from any thread.
    func stop() { watcher.stop() }
}
