import Foundation
import os

/// Codable model of Resources/envision-pro-layout.json.
struct ControlLayout: Codable, Equatable {
    struct USB: Codable, Equatable {
        var vendorId: String
        var productId: String
    }

    struct ImageInfo: Codable, Equatable {
        var file: String
        var width: Double
        var height: Double
        var aspectRatio: Double { height > 0 ? width / height : 1 }
    }

    struct Images: Codable, Equatable {
        var front: ImageInfo
        var back: ImageInfo
        var sideLeft: ImageInfo
        var sideRight: ImageInfo

        func info(for side: Side) -> ImageInfo {
            switch side {
            case .front: return front
            case .back: return back
            case .sideLeft: return sideLeft
            case .sideRight: return sideRight
            }
        }
    }

    enum Kind: String, Codable {
        case button, stick, trigger
        /// A light of the device (see `LightsDescription`): a zone on a picture, not a control that can be pressed. It lives in
        /// `ControlLayout.lights`, never in `controls`, and only the zone machinery sees it (`zoneItems`).
        case light
    }

    enum Side: String, Codable, CaseIterable {
        case front, back, sideLeft, sideRight

        var title: String {
            switch self {
            case .front: return "Front"
            case .back: return "Back"
            case .sideLeft: return "Left side"
            case .sideRight: return "Right side"
            }
        }
    }

    enum LabelAnchor: String, Codable { case center, leading, trailing }

    struct LabelColumns: Codable, Equatable {
        var left: Double
        var right: Double
    }

    /// Extra space reserved beside a view's image for callout labels, as fractions of the image width.
    struct LabelGutters: Codable, Equatable {
        var left: Double
        var right: Double
    }

    struct Control: Codable, Identifiable, Hashable {
        var id: String
        var label: String
        var kind: Kind
        var order: Int
        var view: Side
        /// Fractions of the image width / height.
        var x: Double
        var y: Double
        var radius: Double?
        var shape: String?
        /// Callout label position relative to the control, as fractions of the image width / height.
        var labelDx: Double?
        var labelDy: Double?
        /// "left" or "right": put the label in that view's aligned label column instead of at labelDx/labelDy.
        var labelSide: String?
        /// User-positioned label (edit mode): anchor point as fractions of the image (may lie outside 0...1,
        /// i.e. in the gutters) and which edge of the pill the anchor refers to. Overrides labelSide / labelDx.
        var labelX: Double?
        var labelY: Double?
        var labelAnchor: LabelAnchor?
        /// Intermediate corner points of the leader line, control -> corners -> label, as image fractions.
        /// When nil, `leaderPreset` (if any) computes the corners from the label and control positions.
        var leader: [[Double]]?
        /// "oneCorner" or "twoCorners": orthogonal leader shape recomputed as the label moves.
        var leaderPreset: String?
        /// Where the leader leaves the label: "side" (left/right edge), "below", "above", or nil = auto.
        var leaderAttach: String?
        /// Preset orientation: "hFirst" (horizontal out of the label, then vertical) or "vFirst"; nil = by geometry.
        var leaderOrientation: String?
        /// Hand-adjusted point where the leader meets the label, relative to the pill centre in units of the
        /// pill's width / height (-0.5...0.5). Overrides `leaderAttach` when set.
        var leaderEndDx: Double?
        var leaderEndDy: Double?
        /// Hand-adjusted point where the leader meets the control, as an offset from the control centre
        /// in image fractions. When set the line ends exactly there instead of at the hotspot edge.
        var leaderTargetDx: Double?
        var leaderTargetDy: Double?
        /// The area of the view image this control stands for (see `Zone`). nil, or a zone that cannot be used, means
        /// today's: a circle of `radius` at x, y (a pill when `shape == "pill"`). Left out of the file unless valid.
        @LenientZone var zone: Zone? = nil
        /// nil or true: the control is drawn on its view. false: it waits in the list of zones not placed yet
        /// (view, x, y keep its first placement).
        var placed: Bool?
        /// "This zone follows that one" (see `ZoneFollow`). nil = a zone of its own. Left out of the file unless valid.
        @LenientFollow var follow: ZoneFollow? = nil

        var isLight: Bool { kind == .light }
        var isPill: Bool { shape == "pill" }
        var isPlaced: Bool { placed != false }
        /// `zone` when it can be used, else nil (a zone set in code with a NaN or a zero size is not drawn from).
        var validZone: Zone? { zone.flatMap { $0.isValid ? $0 : nil } }
    }

    var device: String
    var usb: USB
    var images: Images
    var defaultHotspotRadius: Double
    /// Per view (by Side raw value): x positions (fractions of width) of the left and right label columns.
    var labelColumns: [String: LabelColumns]?
    var labelGutters: [String: LabelGutters]?
    var labelFont: LabelFont?
    /// Arrangement of the views: columns left to right, each listing views top to bottom (Side raw values).
    var viewColumns: [[String]]?

    static let defaultViewColumns: [[Side]] = [[.sideLeft], [.front], [.back], [.sideRight]]

    var columns: [[Side]] {
        guard let raw = viewColumns else { return Self.defaultViewColumns }
        let cols = raw.map { $0.compactMap(Side.init(rawValue:)) }.filter { !$0.isEmpty }
        // Every view must appear exactly once; otherwise fall back to the default.
        let all = cols.flatMap { $0 }
        return Set(all).count == Side.allCases.count && all.count == Side.allCases.count ? cols : Self.defaultViewColumns
    }

    /// Move a view one step; crossing a column edge moves it into the neighbouring column (or a new one).
    mutating func moveView(_ side: Side, dx: Int, dy: Int) {
        var cols = columns
        guard let ci = cols.firstIndex(where: { $0.contains(side) }), let ri = cols[ci].firstIndex(of: side) else { return }
        if dy != 0 {
            let target = ri + dy
            guard cols[ci].indices.contains(target) else { return }
            cols[ci].swapAt(ri, target)
        } else if dx != 0 {
            cols[ci].remove(at: ri)
            var target = ci + dx
            if target < 0 { cols.insert([side], at: 0); target = 0 }
            else if target >= cols.count { cols.append([side]) }
            else { cols[target].insert(side, at: min(ri, cols[target].count)) }
            cols.removeAll { $0.isEmpty }
        }
        viewColumns = cols.map { $0.map(\.rawValue) }
    }

    /// Callout text size. Fixed: always `size` points. Scaled: `size` at the image's natural pixel
    /// width, growing and shrinking with the view, locked between `minSize` and `maxSize`.
    struct LabelFont: Codable, Equatable {
        var size: Double = 10
        var scaled: Bool = false
        var minSize: Double = 7
        var maxSize: Double = 16

        static let standard = LabelFont()

        /// Point size for a view drawn `viewScale` times its natural image size.
        func pointSize(viewScale: Double) -> Double {
            guard scaled else { return size }
            return min(max(size * viewScale, minSize), maxSize)
        }
    }

    var font: LabelFont { labelFont ?? .standard }
    var note: String?
    var controls: [Control]
    /// Mirror lines per view (`Side.rawValue`) for zones that follow each other (see `MirrorLine`). Absent for a view = the
    /// one implicit vertical Middle line (`lines(on:)`); a present, empty list = no lines. Left out of the file when nil.
    @LenientLines var mirrorLines: [String: [MirrorLine]]? = nil
    /// The device's lights as the owner placed them (`kind == .light`, see `LightsDescription`), under the top-level key
    /// `lights`. Never part of `controls`, so an older build that reads the file only loses the placements. nil until the
    /// file has any or `mergingDescribedLights` ran. What the file holds is only what differs from the merged default (see
    /// `encode(to:)`); the name comes from the description at merge time.
    var lights: [Control]?
    /// Ids in `lights` the description does not know: kept (so a later description finds them again) and written back, but
    /// never drawn, listed or selected (they are not zone items). Set by `mergingDescribedLights`; not part of the file.
    var undescribedLightIDs: Set<String> = []

    private enum CodingKeys: String, CodingKey {
        case device, usb, images, defaultHotspotRadius, labelColumns, labelGutters, labelFont, viewColumns, note, controls, mirrorLines, lights
    }

    /// Reads the layout exactly as the synthesized decoder did, then drops every follow link to the control itself or in a
    /// cycle (`droppingBadFollows`), so a hand-edited or damaged file can never make followers chase each other.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decode(String.self, forKey: .device)
        usb = try c.decode(USB.self, forKey: .usb)
        images = try c.decode(Images.self, forKey: .images)
        defaultHotspotRadius = try c.decode(Double.self, forKey: .defaultHotspotRadius)
        labelColumns = try c.decodeIfPresent([String: LabelColumns].self, forKey: .labelColumns)
        labelGutters = try c.decodeIfPresent([String: LabelGutters].self, forKey: .labelGutters)
        labelFont = try c.decodeIfPresent(LabelFont.self, forKey: .labelFont)
        viewColumns = try c.decodeIfPresent([[String]].self, forKey: .viewColumns)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        var decoded = try c.decode([Control].self, forKey: .controls)
        _mirrorLines = try c.decode(LenientLines.self, forKey: .mirrorLines)
        // A light is never read as a control: one that is in `controls` (no build writes that) moves to `lights`.
        let strays = decoded.filter { $0.kind == .light }
        decoded.removeAll { $0.kind == .light }
        controls = decoded
        let cleaned = Self.cleanedLights((Self.decodeLights(from: c) ?? []) + strays, controlIDs: Set(decoded.map(\.id)))
        lights = cleaned.isEmpty ? nil : cleaned
        droppingBadFollows()
    }

    /// The `lights` of a file, element by element: an entry that cannot be read is dropped (one log line) and the layout is
    /// kept. nil when the key is absent, `null` or not a list.
    private static func decodeLights(from c: KeyedDecodingContainer<CodingKeys>) -> [Control]? {
        guard c.contains(.lights), !((try? c.decodeNil(forKey: .lights)) ?? false) else { return nil }
        guard let raw = try? c.decode([LenientElement<StoredLight>].self, forKey: .lights) else {
            log.error("lights in the layout is not a list; it is ignored")
            return nil
        }
        return raw.compactMap { element in
            if element.value == nil { log.error("a light in the layout could not be read; it is dropped") }
            return element.value?.control
        }
    }

    /// Writes everything the synthesized encoder wrote, so a layout without lights is byte for byte what it was. A light is
    /// never written into `controls`; `lights` is written only when at least one light differs from its merged default (it is
    /// placed, has a zone, or has a follow link), and an entry holds no name or order (both come from the description).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(device, forKey: .device)
        try c.encode(usb, forKey: .usb)
        try c.encode(images, forKey: .images)
        try c.encode(defaultHotspotRadius, forKey: .defaultHotspotRadius)
        try c.encodeIfPresent(labelColumns, forKey: .labelColumns)
        try c.encodeIfPresent(labelGutters, forKey: .labelGutters)
        try c.encodeIfPresent(labelFont, forKey: .labelFont)
        try c.encodeIfPresent(viewColumns, forKey: .viewColumns)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encode(controls.filter { $0.kind != .light }, forKey: .controls)
        try c.encode(_mirrorLines, forKey: .mirrorLines)
        let entries = (lights ?? []).filter { $0.differsFromMergedDefault }.map(StoredLight.init)
        if !entries.isEmpty { try c.encode(entries, forKey: .lights) }
    }

    var controlsByOrder: [Control] { controls.sorted { $0.order < $1.order } }

    func control(id: String) -> Control? { controls.first { $0.id == id } }

    func radius(of control: Control) -> Double { control.radius ?? defaultHotspotRadius }

    func gutters(for side: Side) -> LabelGutters { labelGutters?[side.rawValue] ?? LabelGutters(left: 0, right: 0) }

    /// Width of the view including its label gutters, in image pixels.
    func framedWidth(for side: Side) -> Double {
        let g = gutters(for: side)
        return images.info(for: side).width * (1 + g.left + g.right)
    }

    // MARK: User layout (edit mode)

    static var userLayoutURL: URL {
        // Same folder rule as the mapping: `GDHUB_SUPPORT_DIR`, a throw-away folder under the unit tests, else
        // ~/Library/Application Support/GDHub.
        MappingStore.defaultURL(fileName: "envision-pro-layout.json")
    }

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    /// The user's edited layout if one was saved, otherwise the bundled one. A file that cannot be decoded is copied to
    /// `layout-backups/unreadable <date>.json` (and logged) before the bundled layout is used, so a later save, which
    /// replaces the file, can never be the end of the only copy. `note` receives the event-log line when that happened.
    static func load(note: ((String) -> Void)? = nil) -> ControlLayout? {
        if let data = try? Data(contentsOf: userLayoutURL) {
            do {
                return try JSONDecoder().decode(ControlLayout.self, from: data).mergingDescribedLights(.bundled)
            } catch {
                let name = keepUnreadable(data)
                log.error("layout file could not be read (\(String(describing: error), privacy: .public)); kept as \(name ?? "(copy failed)", privacy: .public)")
                note?("Layout file could not be read; a copy was kept as \(name ?? "(copy failed)"), using the built-in layout")
            }
        }
        return loadFromBundle()
    }

    static var backupsDirectory: URL { userLayoutURL.deletingLastPathComponent().appendingPathComponent("layout-backups", isDirectory: true) }
    /// Snapshot of the layout as it was when edit mode began; present on disk only while editing.
    static var preEditSnapshotURL: URL { userLayoutURL.deletingLastPathComponent().appendingPathComponent("envision-pro-layout.before-edit.json") }
    /// The layout as it was before the first build with zones saved one. Written once, never overwritten, never pruned.
    static var beforeZonesURL: URL { backupsDirectory.appendingPathComponent(beforeZonesName) }
    private static let beforeZonesName = "layout before zones.json"
    private static let unreadablePrefix = "unreadable "

    private static func encode(_ layout: ControlLayout) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(layout)
    }

    private static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return f.string(from: date)
    }

    /// A file name in `backupsDirectory` for `prefix` + stamp, numbered when that second is taken.
    private static func freshBackupURL(prefix: String, now: Date = Date()) -> URL {
        let fm = FileManager.default
        var url = backupsDirectory.appendingPathComponent("\(prefix)\(stamp(now)).json")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = backupsDirectory.appendingPathComponent("\(prefix)\(stamp(now)) \(n).json")
            n += 1
        }
        return url
    }

    /// Copies bytes of a layout that cannot be decoded into the backups folder (once per distinct content); returns the
    /// file name, or nil when the copy failed.
    @discardableResult
    static func keepUnreadable(_ data: Data, now: Date = Date()) -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            let kept = (try? fm.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
            for url in kept where url.lastPathComponent.hasPrefix(unreadablePrefix) && (try? Data(contentsOf: url)) == data {
                return url.lastPathComponent          // already kept (the app was started again with the same file)
            }
            let url = freshBackupURL(prefix: unreadablePrefix, now: now)
            try data.write(to: url, options: .atomic)
            return url.lastPathComponent
        } catch {
            return nil
        }
    }

    enum WriteOutcome: Equatable {
        /// The file was written; `backedUp` says whether the previous file was copied to `layout-backups`.
        case written(backedUp: Bool)
        /// The file already held exactly this layout.
        case unchanged
        case failed
    }

    /// Saves the layout and reports whether the file now holds it (an unchanged layout counts as saved). The previous
    /// file is kept as a timestamped copy (last 40 kept) unless the content is unchanged or `backup` is false: while
    /// editing, the device asks for a backup only on the first write of a session (the state before the edit) and at
    /// Done, so an hour of autosaves cannot push every older layout out of the 40.
    ///
    /// The first save by a build with zones also writes the pinned copy `layout before zones.json`, once, from the file
    /// as it was (or the bundled layout when there was none).
    @discardableResult
    func saveAsUserLayout(backup: Bool = true) -> Bool { writeUserLayout(backup: backup) != .failed }

    func writeUserLayout(backup: Bool = true) -> WriteOutcome {
        do {
            let fm = FileManager.default
            let dir = Self.userLayoutURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try Self.encode(self)
            let existing = try? Data(contentsOf: Self.userLayoutURL)
            Self.pinBeforeZonesIfNeeded(existing: existing)
            var backedUp = false
            if let existing {
                if existing == data { return .unchanged }
                if backup {
                    try fm.createDirectory(at: Self.backupsDirectory, withIntermediateDirectories: true)
                    try existing.write(to: Self.freshBackupURL(prefix: "layout "), options: .atomic)
                    backedUp = true
                    Self.pruneBackups(keep: 40)
                }
            }
            try data.write(to: Self.userLayoutURL, options: .atomic)
            return .written(backedUp: backedUp)
        } catch {
            Self.log.error("failed to save the user layout: \(String(describing: error), privacy: .public)")
            return .failed
        }
    }

    /// Writes `layout before zones.json` if it is not there yet: the layout file as it is now when it has no zones or
    /// placement flags (a file that already has them is not "before"), else the bundled layout. Best effort.
    private static func pinBeforeZonesIfNeeded(existing: Data?) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: beforeZonesURL.path) else { return }
        var bytes: Data?
        if let existing {
            guard let old = try? JSONDecoder().decode(ControlLayout.self, from: existing),
                  !old.controls.contains(where: { $0.zone != nil || $0.placed != nil }) else { return }
            bytes = existing
        } else if let bundled = loadFromBundle() {
            bytes = try? encode(bundled)
        }
        guard let bytes else { return }
        do {
            try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            try bytes.write(to: beforeZonesURL, options: .atomic)
        } catch {
            log.error("could not write \(beforeZonesName, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// The rotating backups, newest first. Not the pinned copy and not the `unreadable` copies.
    static func backups() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return urls.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("layout ") && $0.lastPathComponent != beforeZonesName }
            .sorted { a, b in
                let da = date(a), db = date(b)
                return da != db ? da > db : a.lastPathComponent > b.lastPathComponent
            }
    }

    /// What "Restore layout from backup" lists: the pinned `layout before zones` first (when it exists), then the newest
    /// `limit` rotating backups.
    static func restorableBackups(limit: Int = 15) -> [URL] {
        (FileManager.default.fileExists(atPath: beforeZonesURL.path) ? [beforeZonesURL] : []) + backups().prefix(limit)
    }

    private static func pruneBackups(keep: Int) {
        for url in backups().dropFirst(keep) { try? FileManager.default.removeItem(at: url) }
    }

    static func load(from url: URL) -> ControlLayout? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(ControlLayout.self, from: data))?.mergingDescribedLights(.bundled)
    }

    func writePreEditSnapshot() {
        try? Self.encode(self).write(to: Self.preEditSnapshotURL, options: .atomic)
    }

    static func clearPreEditSnapshot() { try? FileManager.default.removeItem(at: preEditSnapshotURL) }

    static func deleteUserLayout() {
        try? FileManager.default.removeItem(at: userLayoutURL)
    }

    /// Loads the bundled layout, or nil (with a console message) if it is missing or malformed.
    static func loadFromBundle() -> ControlLayout? {
        guard let url = Bundle.module.url(forResource: "envision-pro-layout", withExtension: "json") else {
            print("ControlLayout: envision-pro-layout.json not found in bundle")
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(ControlLayout.self, from: data).mergingDescribedLights(.bundled)
        } catch {
            print("ControlLayout: failed to load layout: \(error)")
            return nil
        }
    }
}
