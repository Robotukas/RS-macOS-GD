import Foundation
import os

/// Persists the profiles as JSON in the data folder (`envision-pro-profiles.json`, the name from `DeviceFiles`). It is **the one library of every
/// controller** (docs/plans/omega-plan.md §5, V3-Q2): each profile says which controller it belongs to (`Profile.device`), and each controller
/// reads and edits only its own through `ProfilesFile.view(for:)` and `replacingView(of:with:)`. This store is the one writer.
/// The app is the writer; the engine only reads (it watches the file the way `MappingWatcher` watches the mapping).
///
/// - **Backups** (`profile-backups/`, `profiles <yyyy-MM-dd HH-mm-ss-SSS>.json`): the file as it was, whenever a save changes its
///   content; the last `backupsKept` are kept. A save of the same content writes nothing and keeps nothing, and a profile switch never
///   comes here at all (the engine keeps that in `state/`).
/// - **The migration copy** (`migration-<yyyy-MM-dd-HHmm>.json`, a copy of the mapping file as it was before profiles) lives in the same
///   folder but is not one of the backups: pruning never counts it, never removes it.
struct ProfilesStore {
    let url: URL

    /// The library, which is the Envision's file (`DeviceFiles.sharedProfiles`) and the file of every other controller.
    static let envisionPro = ProfilesStore(url: DeviceFiles.envision.profilesURL)

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "profiles")

    init(url: URL) { self.url = url }

    /// The library file that `files` names, in the same folder as `mapping`'s file: the Envision's own layout of the data folder (its mapping and
    /// the library are side by side), or a test's throw-away folder. Another controller's mapping file is in `devices/<id>/`, where the library
    /// is not: it takes `.envisionPro`, the one library, and never this.
    init(besides mapping: MappingStore, files: DeviceFiles) {
        url = mapping.url.deletingLastPathComponent().appendingPathComponent(files.profiles)
    }

    static let backupsKept = 40
    static let backupPrefix = "profiles "
    static let migrationPrefix = "migration-"

    var backupsDirectory: URL { url.deletingLastPathComponent().appendingPathComponent(DeviceFiles.sharedProfileBackups, isDirectory: true) }

    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// The backups, newest first (the migration copy is not one).
    func backups() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        // Without the extension, so a second backup in the same millisecond ("...-123-2") sorts after the first ("...-123"), not before it.
        return urls.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix(Self.backupPrefix) }
            .sorted { $0.deletingPathExtension().lastPathComponent > $1.deletingPathExtension().lastPathComponent }
    }

    /// The migration copies (normally one).
    func migrationCopies() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix(Self.migrationPrefix) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Nil when there is no file; a file that cannot be decoded throws.
    func loadStrict() throws -> ProfilesFile? {
        guard exists else { return nil }
        return try JSONDecoder().decode(ProfilesFile.self, from: Data(contentsOf: url))
    }

    /// The engine's read: a missing or unreadable file gives nil (the unreadable one is logged), and the engine then composes from what it
    /// last had, or from the mapping file's own outputs when it never had a profiles file (`ProfilesFile.migrated`).
    func load() -> ProfilesFile? {
        do { return try loadStrict() } catch {
            Self.log.error("could not read \(url.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The app's start: the profiles file when there is one; an unreadable one is moved aside first (so no later save overwrites the only
    /// copy) and the profiles are made again from the mapping; with no file at all, the migration (`migrate`). `note` gets the event-log line
    /// when something was moved aside.
    func loadOrMigrate(mapping: MappingStore, now: Date = Date(), note: (String) -> Void = { _ in }) -> ProfilesFile {
        do {
            if let file = try loadStrict() { return file }
        } catch {
            let name = moveAside(now: now)
            Self.log.error("profiles file could not be read (\(String(describing: error), privacy: .public)); kept as \(name ?? "(move failed)", privacy: .public)")
            note("Profiles file could not be read; kept as \(name ?? "(move failed)"), starting again from the mapping")
        }
        return migrate(from: mapping, now: now)
    }

    /// The first launch with profiles: copies the mapping file to `profile-backups/migration-<yyyy-MM-dd-HHmm>.json`, then writes the profiles
    /// file with "Default" made from the mapping file's `outputs` (colour Green, `otherApps: [Default]`, no apps). The mapping file itself is not
    /// touched. A mapping file that cannot be read gives an empty Default (the copy is still made: it is the owner's file as it was).
    @discardableResult
    func migrate(from mapping: MappingStore, now: Date = Date()) -> ProfilesFile {
        let fm = FileManager.default
        if fm.fileExists(atPath: mapping.url.path) {
            do {
                try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
                let stamp = Self.stamp(now, format: "yyyy-MM-dd-HHmm")
                var target = backupsDirectory.appendingPathComponent("\(Self.migrationPrefix)\(stamp).json")
                var n = 2
                while fm.fileExists(atPath: target.path) {
                    target = backupsDirectory.appendingPathComponent("\(Self.migrationPrefix)\(stamp)-\(n).json"); n += 1
                }
                try fm.copyItem(at: mapping.url, to: target)
            } catch {
                Self.log.error("could not copy the mapping file for the migration: \(String(describing: error), privacy: .public)")
            }
        }
        let file = ProfilesFile.migrated(from: mapping.load())
        write(file)
        return file
    }

    /// Writes `file`. When the file on disk holds other content (a different value, or one that cannot be read), it is kept first as a backup;
    /// a save of what is already there does nothing.
    func save(_ file: ProfilesFile) {
        let existing = try? Data(contentsOf: url)
        if let existing, let old = try? JSONDecoder().decode(ProfilesFile.self, from: existing), old == file { return }
        if let existing { backUp(existing) }
        write(file)
    }

    /// Moves the file to `<name>.unreadable-<yyyyMMdd-HHmmss>.json` in the same folder; returns the new file name.
    func moveAside(now: Date = Date()) -> String? {
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        let stamp = Self.stamp(now, format: "yyyyMMdd-HHmmss")
        var name = "\(base).unreadable-\(stamp).json"
        var n = 2
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) {
            name = "\(base).unreadable-\(stamp)-\(n).json"
            n += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: dir.appendingPathComponent(name))
            return name
        } catch {
            return nil
        }
    }

    // MARK: Files

    private func write(_ file: ProfilesFile) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(file).write(to: url, options: .atomic)
        } catch {
            Self.log.error("could not save \(url.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// Best effort: a backup that cannot be written must never cost the save itself.
    private func backUp(_ bytes: Data) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            let stamp = Self.stamp(Date(), format: "yyyy-MM-dd HH-mm-ss-SSS")
            var target = backupsDirectory.appendingPathComponent("\(Self.backupPrefix)\(stamp).json")
            var n = 2
            while fm.fileExists(atPath: target.path) {                  // two changes in one millisecond: keep both
                target = backupsDirectory.appendingPathComponent("\(Self.backupPrefix)\(stamp)-\(n).json"); n += 1
            }
            try bytes.write(to: target, options: .atomic)
            for old in backups().dropFirst(Self.backupsKept) { try? fm.removeItem(at: old) }
        } catch {
            Self.log.error("could not back up \(url.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    private static func stamp(_ date: Date, format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: date)
    }
}
