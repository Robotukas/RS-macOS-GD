import Foundation
import os

/// A lasting link from one control's zone to another's: "this zone follows that one" (zones plan, part 2).
///
/// The follower takes the leader's shape, size and turn (`ZoneFollowModel.derive`); on the axes `position` names it also
/// takes the leader's place: the exact reflection across a mirror line when one is chosen for that axis, else the leader's
/// own movement since `anchor` (so it keeps its distance). Mirror lines belong to one picture (`MirrorLine`).
///
/// "Picture edges" (the left <-> right mirror of a pair that sits on two pictures: LT on the left side, RT on the right
/// side) is the special `mirrorV` value `ZoneFollow.pictureEdges`, not a second field: x = 1 - leader.x in fractions, shape
/// flipped, exactly a reflection across 0.5 that no line can move. It cannot collide with a line id (`<side>.line<N>`).
///
/// Lenient like `Zone`: `init(from:)` never throws, a link that cannot be read is invalid (`LenientFollow` turns that into
/// nil, so one bad link never costs the layout).
struct ZoneFollow: Codable, Hashable {
    /// Which of the leader's axes the follower copies: none ("none" in the file), vertical movement (y), horizontal
    /// movement (x), or both.
    enum Position: String, Codable, CaseIterable {
        case off = "none", vertical, horizontal, both

        /// True when the follower's x (left <-> right) is taken from the leader.
        var followsX: Bool { self == .horizontal || self == .both }
        /// True when the follower's y (top <-> bottom) is taken from the leader.
        var followsY: Bool { self == .vertical || self == .both }
    }

    /// The special `mirrorV` that mirrors across the picture edges (x = 1 - leader.x). See the type's note.
    static let pictureEdges = "@picture-edges"

    /// The leader's control id.
    var of: String
    /// A vertical mirror line's id (left <-> right), or `pictureEdges`. nil = not mirrored left <-> right.
    var mirrorV: String?
    /// A horizontal mirror line's id (top <-> bottom). nil = not mirrored top <-> bottom.
    var mirrorH: String?
    var position: Position
    /// The leader's centre (image fractions of the leader's picture) at the last sync; the "keep the distance" move is the
    /// leader's centre now minus this.
    var anchor: [Double]?
    /// Set only by `init(from:)` for something it could not read.
    private(set) var decodeFailed = false

    init(of leader: String, mirrorV: String? = nil, mirrorH: String? = nil, position: Position = .off, anchor: [Double]? = nil) {
        self.of = leader; self.mirrorV = mirrorV; self.mirrorH = mirrorH; self.position = position; self.anchor = anchor
    }

    /// True for a link the layout may hold: a non-empty leader id and an anchor that is absent or two finite numbers. (That
    /// the leader is not the control itself is checked where the control is known: `ControlLayout.droppingBadFollows`.)
    var isValid: Bool {
        guard !decodeFailed, !of.isEmpty else { return false }
        guard let a = anchor else { return true }
        return a.count == 2 && a.allSatisfy(\.isFinite)
    }

    /// The anchor as a pair, when there is one.
    var anchorPoint: (x: Double, y: Double)? {
        guard let a = anchor, a.count == 2 else { return nil }
        return (a[0], a[1])
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey { case of, mirrorV, mirrorH, position, anchor }

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    private static var unreadable: ZoneFollow {
        var f = ZoneFollow(of: "")
        f.decodeFailed = true
        return f
    }

    /// Never throws: anything that is not a usable link decodes as an invalid one.
    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self = Self.unreadable
            Self.log.error("a follow link in the layout is not an object; it is ignored")
            return
        }
        func text(_ key: CodingKeys) -> String? {
            let s = (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil
            return (s?.isEmpty ?? true) ? nil : s
        }
        let raw = (try? c.decodeIfPresent(String.self, forKey: .position)) ?? nil
        self.init(of: text(.of) ?? "", mirrorV: text(.mirrorV), mirrorH: text(.mirrorH),
                  position: raw.flatMap(Position.init(rawValue:)) ?? .off)
        if c.contains(.anchor), !((try? c.decodeNil(forKey: .anchor)) ?? false) {
            if let a = try? c.decode([Double].self, forKey: .anchor) { anchor = a } else { decodeFailed = true }
        }
        if !isValid {
            decodeFailed = true
            Self.log.error("a follow link in the layout has no leader or a bad anchor; it is ignored")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(of, forKey: .of)
        try c.encodeIfPresent(mirrorV, forKey: .mirrorV)
        try c.encodeIfPresent(mirrorH, forKey: .mirrorH)
        try c.encode(position, forKey: .position)
        try c.encodeIfPresent(anchor, forKey: .anchor)
    }
}

/// `Control.follow`: a `ZoneFollow?` that decodes leniently and is left out of the file when it is nil or not valid
/// (the `LenientZone` pattern: a missing key, `null` or a bad link is nil; a layout without links re-encodes byte for byte).
@propertyWrapper
struct LenientFollow: Codable, Hashable {
    var wrappedValue: ZoneFollow?

    init(wrappedValue: ZoneFollow?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let f = try? ZoneFollow(from: decoder)
        wrappedValue = (f?.isValid ?? false) ? f : nil
    }

    func encode(to encoder: Encoder) throws {
        if let f = wrappedValue, f.isValid { try f.encode(to: encoder) }
    }
}

extension KeyedDecodingContainer {
    func decode(_ type: LenientFollow.Type, forKey key: Key) throws -> LenientFollow {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? false) else { return LenientFollow(wrappedValue: nil) }
        let f = try? decode(ZoneFollow.self, forKey: key)
        guard let f, f.isValid else { return LenientFollow(wrappedValue: nil) }
        return LenientFollow(wrappedValue: f)
    }
}

extension KeyedEncodingContainer {
    mutating func encode(_ value: LenientFollow, forKey key: Key) throws {
        guard let f = value.wrappedValue, f.isValid else { return }
        try encode(f, forKey: key)
    }
}

/// A line a follower can mirror across: vertical (mirrors left <-> right) or horizontal (mirrors top <-> bottom), on one
/// picture. `at` is a fraction of that picture's width (vertical) or height (horizontal).
struct MirrorLine: Codable, Hashable, Identifiable {
    enum Axis: String, Codable { case vertical, horizontal }

    var id: String
    var axis: Axis
    var at: Double
    var name: String

    init(id: String, axis: Axis, at: Double, name: String) {
        self.id = id; self.axis = axis; self.at = at; self.name = name
    }

    /// A line the layout may hold: a non-empty id and a finite position inside the picture (0...1).
    var isValid: Bool { !id.isEmpty && at.isFinite && at >= 0 && at <= 1 }

    private enum CodingKeys: String, CodingKey { case id, axis, at, name }

    /// Throws for a line that cannot be read (`LenientLines` drops it); a missing name falls back to the id.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        self.init(id: id, axis: try c.decode(Axis.self, forKey: .axis), at: try c.decode(Double.self, forKey: .at),
                  name: ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? id)
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Reads one array element without ever throwing, so a bad line is skipped and the rest of the array is still read.
private struct Tolerant<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// `ControlLayout.mirrorLines`: lines per picture (`Side.rawValue`), read leniently and written back as they were.
///
/// A missing key, `null` or anything that is not an object is nil (every picture then has the implicit Middle line). Each
/// picture's array is read element by element: a line that cannot be read, has a position outside 0...1 or repeats an id
/// of that picture is dropped (one log line). An empty array is kept and written back: it means "no lines on this
/// picture" and is never turned into the implicit Middle. A layout without the key re-encodes byte for byte.
@propertyWrapper
struct LenientLines: Codable, Hashable {
    var wrappedValue: [String: [MirrorLine]]?

    init(wrappedValue: [String: [MirrorLine]]?) { self.wrappedValue = wrappedValue }

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: AnyKey.self) else {
            Self.log.error("mirrorLines in the layout is not an object; it is ignored")
            wrappedValue = nil
            return
        }
        var out: [String: [MirrorLine]] = [:]
        for key in c.allKeys {
            guard var list = try? c.nestedUnkeyedContainer(forKey: key) else {
                Self.log.error("mirror lines of one picture are not a list; the picture has the Middle line again")
                continue
            }
            var lines: [MirrorLine] = []
            var seen = Set<String>()
            while !list.isAtEnd {
                guard let item = try? list.decode(Tolerant<MirrorLine>.self) else { break }
                guard let line = item.value, line.isValid, seen.insert(line.id).inserted else {
                    Self.log.error("a mirror line in the layout is unreadable, outside the picture or repeated; it is dropped")
                    continue
                }
                lines.append(line)
            }
            out[key.stringValue] = lines
        }
        wrappedValue = out
    }

    func encode(to encoder: Encoder) throws {
        if let v = wrappedValue { try v.encode(to: encoder) }
    }
}

extension KeyedDecodingContainer {
    func decode(_ type: LenientLines.Type, forKey key: Key) throws -> LenientLines {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? false) else { return LenientLines(wrappedValue: nil) }
        guard let d = try? superDecoder(forKey: key) else { return LenientLines(wrappedValue: nil) }
        return (try? LenientLines(from: d)) ?? LenientLines(wrappedValue: nil)
    }
}

extension KeyedEncodingContainer {
    mutating func encode(_ value: LenientLines, forKey key: Key) throws {
        guard let v = value.wrappedValue else { return }
        try encode(v, forKey: key)
    }
}
