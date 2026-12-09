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
        /// The two optional edge pictures (`Side.frontEdge`, `Side.backEdge`): a layout may give them; the Envision's and the Omega's do
        /// not. Left out of the file when nil, so a layout without them is written byte for byte as before.
        var frontEdge: ImageInfo? = nil
        var backEdge: ImageInfo? = nil

        /// The picture of a view, nil for an optional view this layout has no picture for.
        func picture(for side: Side) -> ImageInfo? {
            switch side {
            case .front: return front
            case .back: return back
            case .sideLeft: return sideLeft
            case .sideRight: return sideRight
            case .frontEdge: return frontEdge
            case .backEdge: return backEdge
            }
        }

        /// The size and file of a view's picture. A view the layout has no picture for gets an empty one (zero size): nothing draws such a
        /// view (`ControlLayout.presentSides`), so the arithmetic of a view that is not drawn is never asked.
        func info(for side: Side) -> ImageInfo { picture(for: side) ?? ImageInfo(file: "", width: 0, height: 0) }
    }

    enum Kind: String, Codable {
        case button, stick, trigger
        /// A light of the device (see `LightsDescription`): a zone on a picture, not a control that can be pressed. It lives in
        /// `ControlLayout.lights`, never in `controls`, and only the zone machinery sees it (`zoneItems`).
        case light
    }

    /// The views of a controller. The raw values are what files, ids and tabs store: `front` is the face seen from above and `back` the
    /// underside with the paddles (the owner calls them Top and Bottom: `title`); `frontEdge` and `backEdge` are optional (a layout gives
    /// them a picture or not).
    enum Side: String, Codable, CaseIterable {
        case front, back, sideLeft, sideRight
        /// The edge with the triggers and bumpers (titled Front) and the edge facing the player (titled Back).
        case frontEdge, backEdge

        /// The four views every layout has pictures for.
        static let required: [Side] = [.front, .back, .sideLeft, .sideRight]

        var isOptional: Bool { self == .frontEdge || self == .backEdge }

        var title: String {
            switch self {
            case .front: return "Top"
            case .back: return "Bottom"
            case .sideLeft: return "Left side"
            case .sideRight: return "Right side"
            case .frontEdge: return "Front"
            case .backEdge: return "Back"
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

    /// The views this layout has a picture for, in the order of `Side.allCases`: the four required ones and the optional edge views whose
    /// pictures it has.
    var presentSides: [Side] { Side.allCases.filter { images.picture(for: $0) != nil } }

    /// This layout's own arrangement of its views (the `viewColumns` field). Every controller's page draws the shared window layout
    /// instead (`WindowLayout.columns(for:)`); this field stays in the file, untouched, for an older build.
    var columns: [[Side]] {
        guard let raw = viewColumns else { return Self.defaultViewColumns }
        let cols = raw.map { $0.compactMap(Side.init(rawValue:)) }.filter { !$0.isEmpty }
        // Every view must appear exactly once; otherwise fall back to the default.
        let all = cols.flatMap { $0 }
        let present = presentSides
        return Set(all) == Set(present) && all.count == present.count ? cols : Self.defaultViewColumns
    }

    /// Moves a view one step in an arrangement; crossing a column edge moves it into the neighbouring column (or a new one).
    static func moving(_ side: Side, dx: Int, dy: Int, in columns: [[Side]]) -> [[Side]] {
        var cols = columns
        guard let ci = cols.firstIndex(where: { $0.contains(side) }), let ri = cols[ci].firstIndex(of: side) else { return columns }
        if dy != 0 {
            let target = ri + dy
            guard cols[ci].indices.contains(target) else { return columns }
            cols[ci].swapAt(ri, target)
        } else if dx != 0 {
            cols[ci].remove(at: ri)
            var target = ci + dx
            if target < 0 { cols.insert([side], at: 0); target = 0 }
            else if target >= cols.count { cols.append([side]) }
            else { cols[target].insert(side, at: min(ri, cols[target].count)) }
            cols.removeAll { $0.isEmpty }
        }
        return cols
    }

    /// Move a view one step in this layout's own arrangement (see `moving`).
    mutating func moveView(_ side: Side, dx: Int, dy: Int) {
        viewColumns = Self.moving(side, dx: dx, dy: dy, in: columns).map { $0.map(\.rawValue) }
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

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    // MARK: User layout (edit mode)
    //
    // The Envision's files, as before (`LayoutStore.envision`); another controller's go through its own `LayoutStore`
    // (docs/plans/omega-plan.md §5).

    static var userLayoutURL: URL { LayoutStore.envision.userLayoutURL }

    /// The user's edited layout if one was saved, otherwise the bundled one (`LayoutStore.load`).
    static func load(note: ((String) -> Void)? = nil) -> ControlLayout? { LayoutStore.envision.load(note: note) }

    static var backupsDirectory: URL { LayoutStore.envision.backupsDirectory }
    /// Snapshot of the layout as it was when edit mode began; present on disk only while editing.
    static var preEditSnapshotURL: URL { LayoutStore.envision.preEditSnapshotURL }
    /// The layout as it was before the first build with zones saved one. Written once, never overwritten, never pruned.
    static var beforeZonesURL: URL { LayoutStore.envision.beforeZonesURL }

    @discardableResult
    static func keepUnreadable(_ data: Data, now: Date = Date()) -> String? { LayoutStore.envision.keepUnreadable(data, now: now) }

    enum WriteOutcome: Equatable {
        /// The file was written; `backedUp` says whether the previous file was copied to `layout-backups`.
        case written(backedUp: Bool)
        /// The file already held exactly this layout.
        case unchanged
        case failed
    }

    @discardableResult
    func saveAsUserLayout(backup: Bool = true) -> Bool { LayoutStore.envision.save(self, backup: backup) }

    func writeUserLayout(backup: Bool = true) -> WriteOutcome { LayoutStore.envision.write(self, backup: backup) }

    /// The rotating backups, newest first. Not the pinned copy and not the `unreadable` copies.
    static func backups() -> [URL] { LayoutStore.envision.backups() }

    /// What "Restore layout from backup" lists: the pinned `layout before zones` first (when it exists), then the newest
    /// `limit` rotating backups.
    static func restorableBackups(limit: Int = 15) -> [URL] { LayoutStore.envision.restorableBackups(limit: limit) }

    static func load(from url: URL) -> ControlLayout? { LayoutStore.envision.load(from: url) }

    func writePreEditSnapshot() { LayoutStore.envision.writePreEditSnapshot(self) }

    static func clearPreEditSnapshot() { LayoutStore.envision.clearPreEditSnapshot() }

    static func deleteUserLayout() { LayoutStore.envision.deleteUserLayout() }

    /// Loads the Envision's bundled layout, or nil (with a console message) if it is missing or malformed.
    static func loadFromBundle() -> ControlLayout? { LayoutStore.envision.loadFromBundle() }
}
