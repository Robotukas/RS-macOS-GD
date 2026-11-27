import Foundation
import os

/// The area of a view image that stands for one control: where it lights, where a click lands, where its leader ends.
///
/// Every number is a fraction of the view image, like `Control.x` / `Control.y` (centre and polygon points are fractions
/// of the image width / height; `r`, `w` and `h` are fractions of the image WIDTH, as `Control.radius` is, so a circle
/// stays round on a non-square image). Which fields mean something depends on `shape`; the others stay zero and are not
/// written to the file.
///
/// A zone that cannot be used (unknown shape, a missing or non-positive size, fewer than three points, a number that is
/// not finite) is not an error: `init(from:)` never throws, it makes a zone with `isValid == false`, and a control
/// holding one draws and works from its x, y and radius exactly as before (see `LenientZone`).
struct Zone: Codable, Hashable {
    enum Shape: String, Codable, CaseIterable { case circle, pill, rect, polygon }

    var shape: Shape
    /// Centre (circle, pill, rect). Zero and not written for a polygon, whose centre is derived from its points.
    var cx: Double
    var cy: Double
    /// Circle radius.
    var r: Double
    /// Pill / rect length (along its own x axis before the turn) and thickness. A legacy pill is w = 4r, h = 2r.
    var w: Double
    var h: Double
    /// Pill / rect turn in radians, clockwise as seen in the image's pixels (y points down).
    var rot: Double
    /// Polygon corners as `[x, y]` fractions of the image width / height.
    var pts: [[Double]]
    /// Set only by `init(from:)` for something it could not read.
    private(set) var decodeFailed = false

    /// Smallest size an edit may leave, as a fraction of the image width (about one pixel on a 500 px image).
    static let minSize = 0.002
    /// A polygon keeps at least this many points.
    static let minPolygonPoints = 3

    init(shape: Shape, cx: Double = 0, cy: Double = 0, r: Double = 0, w: Double = 0, h: Double = 0, rot: Double = 0,
         pts: [[Double]] = []) {
        self.shape = shape; self.cx = cx; self.cy = cy; self.r = r; self.w = w; self.h = h; self.rot = rot; self.pts = pts
    }

    static func circle(cx: Double, cy: Double, r: Double) -> Zone { Zone(shape: .circle, cx: cx, cy: cy, r: r) }
    static func pill(cx: Double, cy: Double, w: Double, h: Double, rot: Double = 0) -> Zone {
        Zone(shape: .pill, cx: cx, cy: cy, w: w, h: h, rot: rot)
    }
    static func rect(cx: Double, cy: Double, w: Double, h: Double, rot: Double = 0) -> Zone {
        Zone(shape: .rect, cx: cx, cy: cy, w: w, h: h, rot: rot)
    }
    static func polygon(_ pts: [[Double]]) -> Zone { Zone(shape: .polygon, pts: pts) }

    /// What a stand-in for an unreadable zone looks like; `isValid` is false.
    private static var unreadable: Zone {
        var z = Zone(shape: .circle)
        z.decodeFailed = true
        return z
    }

    /// True when the zone can be drawn: finite numbers, positive sizes, a polygon of at least three `[x, y]` points.
    var isValid: Bool {
        guard !decodeFailed else { return false }
        switch shape {
        case .circle:
            return cx.isFinite && cy.isFinite && r.isFinite && r > 0
        case .pill, .rect:
            return cx.isFinite && cy.isFinite && w.isFinite && h.isFinite && rot.isFinite && w > 0 && h > 0
        case .polygon:
            return pts.count >= Self.minPolygonPoints && pts.allSatisfy { $0.count == 2 && $0[0].isFinite && $0[1].isFinite }
        }
    }

    /// The zone an edit may keep. A number that is not finite (a drag that went wrong, a NaN from a division) never
    /// reaches the layout: the previous zone is kept (nil if there was none). Sizes are clamped to `minSize`, so a zone
    /// can shrink to a dot but never to nothing or a negative size. A polygon with fewer than three points or a malformed
    /// point keeps the previous zone too.
    func sanitized(previous: Zone?) -> Zone? {
        guard [cx, cy, r, w, h, rot].allSatisfy(\.isFinite) else { return previous }
        var z = self
        z.decodeFailed = false
        switch shape {
        case .circle:
            z.r = max(r, Self.minSize)
        case .pill, .rect:
            z.w = max(w, Self.minSize)
            z.h = max(h, Self.minSize)
        case .polygon:
            guard pts.count >= Self.minPolygonPoints, pts.allSatisfy({ $0.count == 2 && $0[0].isFinite && $0[1].isFinite })
            else { return previous }
        }
        return z
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey { case shape, cx, cy, r, w, h, rot, pts }

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    /// Never throws: a zone that is not an object, or whose fields do not fit its shape, decodes as an invalid zone.
    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self = Self.unreadable
            Self.log.error("a zone in the layout is not an object; it is ignored")
            return
        }
        func number(_ key: CodingKeys) -> Double? { (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil }
        let raw = (try? c.decodeIfPresent(String.self, forKey: .shape)) ?? nil
        guard let raw, let shape = Shape(rawValue: raw) else {
            self = Self.unreadable
            Self.log.error("a zone in the layout has an unknown shape; it is ignored")
            return
        }
        self.init(shape: shape, cx: number(.cx) ?? 0, cy: number(.cy) ?? 0, r: number(.r) ?? 0, w: number(.w) ?? 0,
                  h: number(.h) ?? 0, rot: number(.rot) ?? 0,
                  pts: ((try? c.decodeIfPresent([[Double]].self, forKey: .pts)) ?? nil) ?? [])
        let hasCentre = c.contains(.cx) && c.contains(.cy)
        if shape != .polygon && !hasCentre { decodeFailed = true }
        if !isValid {
            decodeFailed = true
            Self.log.error("a zone in the layout is missing or has a bad \(shape.rawValue, privacy: .public) size or points; it is ignored")
        }
    }

    /// Writes only the fields that mean something for the shape. An invalid zone is never written (`LenientZone` skips
    /// it), so a layout file never holds one.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shape, forKey: .shape)
        switch shape {
        case .circle:
            try c.encode(cx, forKey: .cx); try c.encode(cy, forKey: .cy); try c.encode(r, forKey: .r)
        case .pill, .rect:
            try c.encode(cx, forKey: .cx); try c.encode(cy, forKey: .cy)
            try c.encode(w, forKey: .w); try c.encode(h, forKey: .h); try c.encode(rot, forKey: .rot)
        case .polygon:
            try c.encode(pts, forKey: .pts)
        }
    }
}

/// `Control.zone`: a `Zone?` that decodes leniently and is left out of the file when it is nil or not valid.
///
/// Control's Codable is synthesized for some thirty fields; a property wrapper keeps it that way. The two container
/// overloads below are what the synthesized code picks for this type: a missing key, `null` or an unusable zone gives
/// nil (one bad zone must never make the whole layout fall back to the bundled one), and encoding skips the key unless
/// the zone is valid, so a layout without zones re-encodes byte for byte as it was read.
@propertyWrapper
struct LenientZone: Codable, Hashable {
    var wrappedValue: Zone?

    init(wrappedValue: Zone?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let z = try? Zone(from: decoder)
        wrappedValue = (z?.isValid ?? false) ? z : nil
    }

    func encode(to encoder: Encoder) throws {
        if let z = wrappedValue, z.isValid { try z.encode(to: encoder) }
    }
}

extension KeyedDecodingContainer {
    func decode(_ type: LenientZone.Type, forKey key: Key) throws -> LenientZone {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? false) else { return LenientZone(wrappedValue: nil) }
        let z = try? decode(Zone.self, forKey: key)
        guard let z, z.isValid else { return LenientZone(wrappedValue: nil) }
        return LenientZone(wrappedValue: z)
    }
}

extension KeyedEncodingContainer {
    mutating func encode(_ value: LenientZone, forKey key: Key) throws {
        guard let z = value.wrappedValue, z.isValid else { return }
        try encode(z, forKey: key)
    }
}
