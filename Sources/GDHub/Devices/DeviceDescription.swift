import Foundation
import os

/// One USB identity a device shows (a vendor/product pair) and what that identity means. Roles in use: "linked" (the receiver with
/// a controller on it), "idle" (the receiver with no controller), "pcMode" (the receiver's PC position), "cable" (the controller
/// itself on a cable). In JSON the ids are hex strings like "0x1b1c"; a plain integer is read too.
struct DeviceIdentity: Codable, Equatable, Hashable, Sendable {
    var vendorId: Int
    var productId: Int
    var role: String

    init(vendorId: Int, productId: Int, role: String) {
        self.vendorId = vendorId
        self.productId = productId
        self.role = role
    }

    private enum Keys: String, CodingKey { case vendorId, productId, role }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        vendorId = try Self.number(c, .vendorId)
        productId = try Self.number(c, .productId)
        role = try c.decode(String.self, forKey: .role)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(Self.hex(vendorId), forKey: .vendorId)
        try c.encode(Self.hex(productId), forKey: .productId)
        try c.encode(role, forKey: .role)
    }

    static func hex(_ n: Int) -> String { "0x" + String(n, radix: 16) }

    /// A hex string ("0x1b1c" or "1b1c"), or nil when it is not one. `DevMatch` (a listening template's ids) reads its numbers the
    /// same way.
    static func parseHex(_ text: String) -> Int? {
        let s = text.trimmingCharacters(in: .whitespaces).lowercased()
        return Int(s.hasPrefix("0x") ? String(s.dropFirst(2)) : s, radix: 16)
    }

    /// A hex string ("0x1b1c" or "1b1c") or a plain integer.
    private static func number(_ c: KeyedDecodingContainer<Keys>, _ key: Keys) throws -> Int {
        if let n = try? c.decode(Int.self, forKey: key) { return n }
        let s = try c.decode(String.self, forKey: key)
        guard let n = parseHex(s) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not a hex number: \(s.trimmingCharacters(in: .whitespaces).lowercased())")
        }
        return n
    }

    /// The pair alone, for watching the USB registry.
    var usbID: USBID { USBID(vendor: vendorId, product: productId) }
}

/// What the Developer input monitor reads of a device besides its HID interfaces, as data (`listen` in a description file): the USB
/// interfaces it may open and read by their interrupt IN endpoint (by class triple, as a listening template's `match.usbInterfaces`),
/// and the words that say what each identity's role is ("PC position").
struct DeviceListen: Codable, Equatable, Sendable {
    var usbInterfaces: [DevUSBInterfaceMatch]?
    var roleWords: [String: String]?
}

/// What one decoded signal is on the device (a row of `signals`): the drawing's control it belongs to (nil when it has none of its own),
/// the controls that send the very same signal in this connection (GDHub cannot tell them apart), and further controls that light with
/// it (a hat's diagonal is two directions). Control ids are those of the device's layout file.
struct DeviceSignalRow: Codable, Equatable, Sendable {
    var control: String?
    /// Controls that always send this same signal (the touchpad's two halves both click as one bit).
    var same: [String]?
    var also: [String]?
    /// Controls that may send this signal, depending on the controller's own onboard profile, which GDHub cannot see (the Omega's
    /// paddles and side buttons copy other buttons, and what they copy changes with that profile; measured 2026-12-05/06).
    var maybe: [String]?
}

/// The rows of one or more roles: the name a decoded signal has in that connection (a HID usage's word such as "Button 2", "Hat 0 (N)",
/// "Rx", or an Xbox-protocol name such as "A", "LT") mapped to what it is.
struct DeviceSignalGroup: Codable, Equatable, Sendable {
    var roles: [String]
    var rows: [String: DeviceSignalRow]
}

/// What GDHub knows of a device before it decodes anything: its id, its name and the USB identities it shows (description step 0 of
/// the Omega plan, §1). Unknown keys in a file are ignored.
struct DeviceDescription: Codable, Equatable, Sendable {
    var id: String
    var displayName: String
    var identities: [DeviceIdentity]
    /// nil: the device has no Developer input monitor (the Envision, whose page has its own).
    var listen: DeviceListen?
    /// The names and lighting of the monitor's signals, per role; nil with `listen`.
    var signals: [DeviceSignalGroup]?

    init(id: String, displayName: String, identities: [DeviceIdentity], listen: DeviceListen? = nil, signals: [DeviceSignalGroup]? = nil) {
        self.id = id; self.displayName = displayName; self.identities = identities; self.listen = listen; self.signals = signals
    }

    /// The signal rows of an identity's role (every group that names it, later groups over earlier ones); empty when there are none.
    func signalRows(forRole role: String) -> [String: DeviceSignalRow] {
        var out: [String: DeviceSignalRow] = [:]
        for g in signals ?? [] where g.roles.contains(role) { out.merge(g.rows) { _, new in new } }
        return out
    }

    /// Why this description cannot be used on its own, or nil.
    var problem: String? {
        if id.trimmingCharacters(in: .whitespaces).isEmpty { return "the id is empty" }
        if displayName.trimmingCharacters(in: .whitespaces).isEmpty { return "the display name is empty" }
        if identities.isEmpty { return "no identities" }
        var seen = Set<USBID>()
        for i in identities {
            if i.role.trimmingCharacters(in: .whitespaces).isEmpty { return "an identity has no role" }
            if !(0...0xFFFF).contains(i.vendorId) || !(0...0xFFFF).contains(i.productId) { return "an id is out of range" }
            if !seen.insert(i.usbID).inserted { return "an identity is listed twice" }
        }
        let roles = Set(identities.map(\.role))
        for g in signals ?? [] where !g.roles.allSatisfy(roles.contains) { return "a signals group names a role no identity has" }
        return nil
    }
}

/// Every device GDHub lists. The Envision's description is compiled in; the others are bundled `<id>-device.json` files.
enum DeviceRegistry {
    static let envisionID = "envision-pro"

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "devices")

    /// The Envision Pro, compiled in: it never depends on decoding a file. A test pins it to `EnvisionProDevice`.
    static let envision = DeviceDescription(
        id: envisionID, displayName: "SCUF Envision Pro",
        identities: [DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a08, role: "linked"),
                     DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a09, role: "idle")])

    /// The Envision first, then every valid bundled description sorted by id.
    static let all: [DeviceDescription] = load(files: bundledFiles())

    /// Every description but the Envision's: the devices that are listed with no screen of their own yet.
    static var listed: [DeviceDescription] { Array(all.dropFirst()) }

    /// The `<id>-device.json` files of the module bundle, by file name.
    static func bundledFiles() -> [(name: String, data: Data)] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        return urls.filter { $0.lastPathComponent.hasSuffix("-device.json") }
            .compactMap { url in (try? Data(contentsOf: url)).map { (name: url.lastPathComponent, data: $0) } }
    }

    /// The Envision, then the valid descriptions among `files`, sorted by id. A file that does not decode, or fails its checks
    /// (empty id, no identities, an id or an identity already taken by an earlier device), is skipped and logged once; the rest load.
    static func load(files: [(name: String, data: Data)]) -> [DeviceDescription] {
        var result = [envision]
        var ids: Set<String> = [envision.id]
        var usb = Set(envision.identities.map(\.usbID))
        var decoded: [(name: String, description: DeviceDescription)] = []
        for file in files.sorted(by: { $0.name < $1.name }) {
            do {
                decoded.append((file.name, try JSONDecoder().decode(DeviceDescription.self, from: file.data)))
            } catch {
                log.error("\(file.name, privacy: .public): not read, it does not decode; the device is not listed")
            }
        }
        for (name, d) in decoded.sorted(by: { $0.description.id < $1.description.id }) {
            if let why = d.problem {
                log.error("\(name, privacy: .public): not used, \(why, privacy: .public); the device is not listed")
                continue
            }
            if ids.contains(d.id) {
                log.error("\(name, privacy: .public): not used, the id is already taken; the device is not listed")
                continue
            }
            if d.identities.contains(where: { usb.contains($0.usbID) }) {
                log.error("\(name, privacy: .public): not used, an identity belongs to another device; the device is not listed")
                continue
            }
            ids.insert(d.id)
            usb.formUnion(d.identities.map(\.usbID))
            result.append(d)
        }
        return result
    }
}
