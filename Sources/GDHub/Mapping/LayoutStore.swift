import Foundation
import os

/// One controller's layout files: the saved layout, the snapshot taken when Edit layout began, the backups, the restore list and the bundled
/// drawing (docs/plans/omega-plan.md §5, "Files per device"). Every path comes from `DeviceFiles`, so a store can only ever touch its own
/// controller's files: with the Envision's fixed names, one device's pre-edit recovery once put another device's snapshot into its own
/// layout (the 2026-11-10 incident).
///
/// The Envision's store is `LayoutStore.envision`; `ControlLayout`'s static forms (`userLayoutURL`, `load()`, `restorableBackups`, ...) are its
/// wrappers, so every existing call and pin compiles and behaves as before.
struct LayoutStore {
    let files: DeviceFiles
    /// The lights description merged into a loaded layout (`ControlLayout.mergingDescribedLights`): the Envision's. nil: what the file holds is
    /// what is drawn (a controller whose lights are not described).
    let lights: LightsDescription?

    /// The Envision's layout, always merged with its lights.
    static let envision = LayoutStore(files: .envision, lights: .bundled)

    init(files: DeviceFiles, lights: LightsDescription? = nil) {
        self.files = files
        self.lights = lights
    }

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")
    static let beforeZonesName = "layout before zones.json"
    private static let unreadablePrefix = "unreadable "
    static let backupsKept = 40

    // MARK: Paths

    var userLayoutURL: URL { files.layoutURL }
    var backupsDirectory: URL { files.layoutBackupsURL }
    /// Snapshot of the layout as it was when edit mode began; present on disk only while editing.
    var preEditSnapshotURL: URL { files.layoutBeforeEditURL }
    /// The layout as it was before the first build with zones saved one. Written once, never overwritten, never pruned.
    var beforeZonesURL: URL { backupsDirectory.appendingPathComponent(Self.beforeZonesName) }

    // MARK: Reading

    /// The bundled drawing of this controller (`<id>-layout.json`), merged with its lights when it has them; nil (with a console message) when it
    /// is missing or malformed.
    func loadFromBundle() -> ControlLayout? {
        let name = ControlLayout.bundledLayoutName(forDevice: files.deviceID)
        guard let url = Bundle.module.url(forResource: name, withExtension: "json") else {
            print("ControlLayout: \(name).json not found in bundle")
            return nil
        }
        do {
            let layout = try JSONDecoder().decode(ControlLayout.self, from: Data(contentsOf: url))
            return merged(layout)
        } catch {
            print("ControlLayout: failed to load layout: \(error)")
            return nil
        }
    }

    private func merged(_ layout: ControlLayout) -> ControlLayout {
        lights.map { layout.mergingDescribedLights($0) } ?? layout
    }

    /// The saved layout if one was saved, otherwise the bundled one. A file that cannot be decoded is copied to
    /// `layout-backups/unreadable <date>.json` (and logged) before the bundled layout is used, so a later save, which
    /// replaces the file, can never be the end of the only copy. `note` receives the event-log line when that happened.
    func load(note: ((String) -> Void)? = nil) -> ControlLayout? {
        if let data = try? Data(contentsOf: userLayoutURL) {
            do {
                return merged(try JSONDecoder().decode(ControlLayout.self, from: data))
            } catch {
                let name = keepUnreadable(data)
                Self.log.error("layout file could not be read (\(String(describing: error), privacy: .public)); kept as \(name ?? "(copy failed)", privacy: .public)")
                note?("Layout file could not be read; a copy was kept as \(name ?? "(copy failed)"), using the built-in layout")
            }
        }
        return loadFromBundle()
    }

    /// A layout file at `url` (a backup, the snapshot), merged as `load` merges; nil when it cannot be read.
    func load(from url: URL) -> ControlLayout? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(ControlLayout.self, from: data)).map(merged)
    }

    // MARK: Writing

    static func encode(_ layout: ControlLayout) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(layout)
    }

    private static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return f.string(from: date)
    }

    /// A file name in `backupsDirectory` for `prefix` + stamp, numbered when that second is taken.
    private func freshBackupURL(prefix: String, now: Date = Date()) -> URL {
        let fm = FileManager.default
        var url = backupsDirectory.appendingPathComponent("\(prefix)\(Self.stamp(now)).json")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = backupsDirectory.appendingPathComponent("\(prefix)\(Self.stamp(now)) \(n).json")
            n += 1
        }
        return url
    }

    /// Copies bytes of a layout that cannot be decoded into the backups folder (once per distinct content); returns the
    /// file name, or nil when the copy failed.
    @discardableResult
    func keepUnreadable(_ data: Data, now: Date = Date()) -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            let kept = (try? fm.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
            for url in kept where url.lastPathComponent.hasPrefix(Self.unreadablePrefix) && (try? Data(contentsOf: url)) == data {
                return url.lastPathComponent          // already kept (the app was started again with the same file)
            }
            let url = freshBackupURL(prefix: Self.unreadablePrefix, now: now)
            try data.write(to: url, options: .atomic)
            return url.lastPathComponent
        } catch {
            return nil
        }
    }

    /// Saves `layout` and reports whether the file now holds it (an unchanged layout counts as saved). The previous
    /// file is kept as a timestamped copy (last 40 kept) unless the content is unchanged or `backup` is false: while
    /// editing, the device asks for a backup only on the first write of a session (the state before the edit) and at
    /// Done, so an hour of autosaves cannot push every older layout out of the 40.
    ///
    /// The first save by a build with zones also writes the pinned copy `layout before zones.json`, once, from the file
    /// as it was (or the bundled layout when there was none).
    func write(_ layout: ControlLayout, backup: Bool = true) -> ControlLayout.WriteOutcome {
        do {
            let fm = FileManager.default
            let dir = userLayoutURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try Self.encode(layout)
            let existing = try? Data(contentsOf: userLayoutURL)
            pinBeforeZonesIfNeeded(existing: existing)
            var backedUp = false
            if let existing {
                if existing == data { return .unchanged }
                if backup {
                    try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
                    try existing.write(to: freshBackupURL(prefix: "layout "), options: .atomic)
                    backedUp = true
                    pruneBackups(keep: Self.backupsKept)
                }
            }
            try data.write(to: userLayoutURL, options: .atomic)
            return .written(backedUp: backedUp)
        } catch {
            Self.log.error("failed to save the user layout: \(String(describing: error), privacy: .public)")
            return .failed
        }
    }

    @discardableResult
    func save(_ layout: ControlLayout, backup: Bool = true) -> Bool { write(layout, backup: backup) != .failed }

    /// Writes `layout before zones.json` if it is not there yet: the layout file as it is now when it has no zones or
    /// placement flags (a file that already has them is not "before"), else the bundled layout. Best effort.
    private func pinBeforeZonesIfNeeded(existing: Data?) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: beforeZonesURL.path) else { return }
        var bytes: Data?
        if let existing {
            guard let old = try? JSONDecoder().decode(ControlLayout.self, from: existing),
                  !old.controls.contains(where: { $0.zone != nil || $0.placed != nil }) else { return }
            bytes = existing
        } else if let bundled = loadFromBundle() {
            bytes = try? Self.encode(bundled)
        }
        guard let bytes else { return }
        do {
            try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            try bytes.write(to: beforeZonesURL, options: .atomic)
        } catch {
            Self.log.error("could not write \(Self.beforeZonesName, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Backups

    /// The rotating backups, newest first. Not the pinned copy and not the `unreadable` copies.
    func backups() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return urls.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("layout ") && $0.lastPathComponent != Self.beforeZonesName }
            .sorted { a, b in
                let da = date(a), db = date(b)
                return da != db ? da > db : a.lastPathComponent > b.lastPathComponent
            }
    }

    /// What "Restore layout from backup" lists: the pinned `layout before zones` first (when it exists), then the newest
    /// `limit` rotating backups.
    func restorableBackups(limit: Int = 15) -> [URL] {
        (FileManager.default.fileExists(atPath: beforeZonesURL.path) ? [beforeZonesURL] : []) + backups().prefix(limit)
    }

    private func pruneBackups(keep: Int) {
        for url in backups().dropFirst(keep) { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Edit layout

    func writePreEditSnapshot(_ layout: ControlLayout) {
        // The controller's folder may not exist yet (a controller that never saved a layout).
        try? FileManager.default.createDirectory(at: preEditSnapshotURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Self.encode(layout).write(to: preEditSnapshotURL, options: .atomic)
    }

    func clearPreEditSnapshot() { try? FileManager.default.removeItem(at: preEditSnapshotURL) }

    func deleteUserLayout() { try? FileManager.default.removeItem(at: userLayoutURL) }

    /// If the app was quit (or relaunched) while editing, autosave has already written the in-progress state of **this controller's** layout.
    /// Returns the layout from before that session (this controller's own snapshot) after keeping the autosaved one as a backup and writing the
    /// snapshot back; nil when this controller has no snapshot. It reads, writes and removes only this controller's files, whatever another
    /// controller has on disk.
    func recoverInterruptedEdit(current: ControlLayout?) -> ControlLayout? {
        guard let snapshot = load(from: preEditSnapshotURL) else { return nil }
        if let current { save(current) }          // keeps a backup of the autosaved in-progress state
        save(snapshot)
        clearPreEditSnapshot()
        return snapshot
    }
}
