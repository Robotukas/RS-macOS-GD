import Foundation
import os

/// How the views of a controller are arranged in the window: the columns, left to right, each listing its views top to bottom. One
/// arrangement for every game controller (the owner, 2026-12-09: "view split always supposed to be same between game controller group, I
/// mean windows layout not the image itself"): moving a view on one controller's page moves it on all of them. The pictures, the label
/// places, the label gutters and the zones stay each controller's (`ControlLayout`).
///
/// It lives in `window-layout.json` in the data folder, beside the Envision's files, with rotating backups in `window-layout-backups/`. The
/// per-controller layout files keep their own `viewColumns` field untouched (an older build still reads it); it is ignored once this file exists.
struct WindowLayoutStore {
    static let fileName = "window-layout.json"
    static let backupsName = "window-layout-backups"
    static let backupsKept = 40
    private static let unreadablePrefix = "unreadable "
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    /// What a controller starts from when the Envision has no arrangement saved: the Top over the Bottom, the sides beside.
    static let defaultColumns: [[ControlLayout.Side]] = [[.sideLeft], [.front, .back], [.sideRight]]

    /// nil: the data folder (`MappingStore.defaultURL`, a throw-away folder under the unit tests). A test gives its own.
    private let root: URL?

    init(root: URL? = nil) { self.root = root }

    func url(_ relative: String) -> URL {
        if let root { return root.appendingPathComponent(relative) }
        return MappingStore.defaultURL(fileName: relative)
    }

    var fileURL: URL { url(Self.fileName) }
    var backupsURL: URL { url(Self.backupsName) }
    /// The Envision's files in the same folder: where the arrangement the owner made so far is read from, once.
    private var envisionFiles: DeviceFiles { root.map { DeviceFiles.envision.inFolder($0) } ?? .envision }

    /// The file's one field: raw values of `ControlLayout.Side`.
    private struct File: Codable { var viewColumns: [[String]] }
    private struct EnvisionColumns: Decodable { var viewColumns: [[String]]? }

    /// The raw arrangement as a list of columns of views: every name that is a view once, empty columns dropped (a view named twice keeps its first place).
    static func sanitized(_ raw: [[String]]) -> [[ControlLayout.Side]] {
        var seen = Set<ControlLayout.Side>()
        return raw.map { column in
            column.compactMap(ControlLayout.Side.init(rawValue:)).filter { seen.insert($0).inserted }
        }.filter { !$0.isEmpty }
    }

    /// The arrangement to draw: the file; when there is none, the Envision's saved arrangement (what the owner arranged), else the default,
    /// written as the file so that it exists from now on. An unreadable file is kept as `unreadable <date>.json` in the backups and the
    /// arrangement is then worked out as if there were none.
    func load() -> [[ControlLayout.Side]] {
        if let data = try? Data(contentsOf: fileURL) {
            if let file = try? JSONDecoder().decode(File.self, from: data) { return Self.sanitized(file.viewColumns) }
            Self.log.error("window-layout.json could not be read; a copy is kept")
            keepUnreadable(data)
        }
        let made = migrated() ?? Self.defaultColumns
        _ = write(made, backup: false)
        return made
    }

    /// The Envision's saved `viewColumns`, when they name exactly its four views (what its page drew); nil otherwise.
    private func migrated() -> [[ControlLayout.Side]]? {
        guard let data = try? Data(contentsOf: envisionFiles.layoutURL),
              let raw = (try? JSONDecoder().decode(EnvisionColumns.self, from: data))?.viewColumns else { return nil }
        let cols = Self.sanitized(raw)
        let all = cols.flatMap { $0 }
        return Set(all) == Set(ControlLayout.Side.required) && all.count == ControlLayout.Side.required.count ? cols : nil
    }

    static func encode(_ columns: [[ControlLayout.Side]]) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(File(viewColumns: columns.map { $0.map(\.rawValue) }))
    }

    enum Outcome: Equatable { case written(backedUp: Bool), unchanged, failed }

    /// Saves the arrangement. The previous file is kept as a timestamped copy (last 40 kept) unless the content is unchanged or `backup` is false.
    @discardableResult
    func write(_ columns: [[ControlLayout.Side]], backup: Bool) -> Outcome {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Self.encode(columns)
            let existing = try? Data(contentsOf: fileURL)
            var backedUp = false
            if let existing {
                if existing == data { return .unchanged }
                if backup {
                    try fm.createDirectory(at: backupsURL, withIntermediateDirectories: true)
                    try existing.write(to: freshBackupURL(prefix: "window-layout "), options: .atomic)
                    backedUp = true
                    for url in backups().dropFirst(Self.backupsKept) { try? fm.removeItem(at: url) }
                }
            }
            try data.write(to: fileURL, options: .atomic)
            return .written(backedUp: backedUp)
        } catch {
            Self.log.error("failed to save window-layout.json: \(String(describing: error), privacy: .public)")
            return .failed
        }
    }

    /// The rotating backups, newest first (not the `unreadable` copies).
    func backups() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsURL, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return urls.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("window-layout ") }
            .sorted { a, b in
                let da = date(a), db = date(b)
                return da != db ? da > db : a.lastPathComponent > b.lastPathComponent
            }
    }

    private static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return f.string(from: date)
    }

    private func freshBackupURL(prefix: String, now: Date = Date()) -> URL {
        let fm = FileManager.default
        var url = backupsURL.appendingPathComponent("\(prefix)\(Self.stamp(now)).json")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = backupsURL.appendingPathComponent("\(prefix)\(Self.stamp(now)) \(n).json")
            n += 1
        }
        return url
    }

    private func keepUnreadable(_ data: Data) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: backupsURL, withIntermediateDirectories: true)
            let kept = (try? fm.contentsOfDirectory(at: backupsURL, includingPropertiesForKeys: nil)) ?? []
            for url in kept where url.lastPathComponent.hasPrefix(Self.unreadablePrefix) && (try? Data(contentsOf: url)) == data { return }
            try data.write(to: freshBackupURL(prefix: Self.unreadablePrefix), options: .atomic)
        } catch {
            Self.log.error("could not keep the unreadable window-layout.json")
        }
    }
}

/// The shared arrangement, live: every controller's page and every `EditableLayout` hold this one object, so a change on one page shows at
/// once on all of them (they forward its `objectWillChange`).
@MainActor
final class WindowLayout: ObservableObject {
    /// The data folder's one (the app's). Tests build their own over a folder of their own.
    static let shared = WindowLayout(store: WindowLayoutStore())

    let store: WindowLayoutStore
    /// The saved arrangement as it is, over every view any controller may have; what a page draws is `columns(for:)` of it.
    @Published private(set) var arrangement: [[ControlLayout.Side]]
    /// True once this edit session has written its one backup (the file as it was before the session changed it).
    private var sessionBackedUp = false

    init(store: WindowLayoutStore) {
        self.store = store
        self.arrangement = store.load()
    }

    /// An edit session begins (Edit layout on any controller): its first change keeps a backup of the file as it was.
    func beginSession() { sessionBackedUp = false }

    /// The columns of views a controller with `layout` draws: the arrangement, with the views it has no picture for skipped; a view it has
    /// that the arrangement does not name is placed by the default rule (`frontEdge` first in the column that holds Top, `backEdge` last in the
    /// column that holds Bottom). An arrangement that lacks one of the four required views is not used (the default is).
    func columns(for layout: ControlLayout?) -> [[ControlLayout.Side]] {
        Self.columns(arrangement: arrangement, present: layout?.presentSides ?? ControlLayout.Side.required)
    }

    nonisolated static func columns(arrangement: [[ControlLayout.Side]], present: [ControlLayout.Side]) -> [[ControlLayout.Side]] {
        let have = Set(arrangement.flatMap { $0 })
        let usable = ControlLayout.Side.required.allSatisfy { have.contains($0) } ? arrangement : WindowLayoutStore.defaultColumns
        let wanted = Set(present)
        var cols = usable.map { $0.filter(wanted.contains) }.filter { !$0.isEmpty }
        let placed = Set(cols.flatMap { $0 })
        if wanted.contains(.frontEdge), !placed.contains(.frontEdge) {
            if let ci = cols.firstIndex(where: { $0.contains(.front) }) { cols[ci].insert(.frontEdge, at: 0) } else { cols.append([.frontEdge]) }
        }
        if wanted.contains(.backEdge), !placed.contains(.backEdge) {
            if let ci = cols.firstIndex(where: { $0.contains(.back) }) { cols[ci].append(.backEdge) } else { cols.append([.backEdge]) }
        }
        return cols
    }

    /// Saves the arrangement a controller with `layout` now shows, as the one for every controller. Views that controller has no picture for,
    /// which the saved arrangement names, keep their place next to the view they followed.
    func setColumns(_ shown: [[ControlLayout.Side]]) {
        set(Self.merging(hiddenFrom: arrangement, into: shown))
    }

    /// Puts an arrangement back as it was (Undo, Cancel), as it is.
    func restore(_ columns: [[ControlLayout.Side]]) { set(columns) }

    private func set(_ columns: [[ControlLayout.Side]]) {
        guard columns != arrangement else { return }
        arrangement = columns
        if case .written(let backedUp) = store.write(columns, backup: !sessionBackedUp) { sessionBackedUp = sessionBackedUp || backedUp }
    }

    /// `new` with the views of `old` that it does not show put back: each after the view before it in its old column that is in the result,
    /// else before the next one that is shown, else in a column of its own at the end.
    nonisolated static func merging(hiddenFrom old: [[ControlLayout.Side]], into new: [[ControlLayout.Side]]) -> [[ControlLayout.Side]] {
        let shown = Set(new.flatMap { $0 })
        var result = new
        func position(of side: ControlLayout.Side) -> (Int, Int)? {
            for (ci, col) in result.enumerated() { if let ri = col.firstIndex(of: side) { return (ci, ri) } }
            return nil
        }
        for col in old {
            for (i, side) in col.enumerated() where !shown.contains(side) {
                if let prev = col[..<i].last(where: { position(of: $0) != nil }), let (ci, ri) = position(of: prev) {
                    result[ci].insert(side, at: ri + 1)
                } else if let next = col[(i + 1)...].first(where: shown.contains), let (ci, ri) = position(of: next) {
                    result[ci].insert(side, at: ri)
                } else {
                    result.append([side])
                }
            }
        }
        return result
    }
}
