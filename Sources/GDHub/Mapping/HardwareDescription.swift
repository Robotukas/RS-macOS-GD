import Foundation
import os

/// What a device's control channel offers, read from a bundled description file (`Resources/envision-pro-hardware.json`): the
/// channel's targets, the mode property and its values, the keep-alive, the lighting resource and the key-assignment table.
/// Read only: it is never copied to the data folder and never written. Numbers are decimal.
///
/// Feature code reads every one of these numbers from here (the takeover guard, Developer mode later); another device gets its
/// own file. The packet formats themselves (open, write, read, close) stay in `BragiPacket`.
///
/// Tolerant like `LightsDescription`: `init(from:)` never throws. A section that cannot be read, or that fails its checks, is
/// left out and named in `problems`; the device then simply has no such capability (every operation that needs it is refused),
/// the rest is kept. A file that is not an object gives an empty description.
struct HardwareDescription: Equatable, Decodable {
    struct Targets: Equatable {
        var controller: UInt8
        var receiver: UInt8
    }

    /// The property that switches the controller between its own settings (hardware) and the app's (software).
    struct Mode: Equatable {
        var property: UInt8
        var hardware: UInt32
        var software: UInt32
    }

    struct Heartbeat: Equatable {
        var command: UInt8
        var targets: [UInt8]
        var intervalSeconds: Double
    }

    struct Lighting: Equatable {
        var resource: UInt8
        var handle: UInt8
        var leds: Int
        /// Only "planarRGB" is known: red of every LED, then green, then blue.
        var format: String
        /// A channel value below this is raised to it (a 0 is never written).
        var minValue: UInt8

        static let planarRGB = "planarRGB"
    }

    struct KeyTable: Equatable {
        var resource: UInt8
        var handle: UInt8
        var length: Int
        /// The byte for "the key keeps its own job" and for "the key goes to the app".
        var keep: UInt8
        var toApp: UInt8
        /// The layout's control id -> the byte that decides the key. Every other byte is the controller's own and is written back
        /// exactly as it was read (there are no fixed bytes and no default table: a table is only ever the copy that was read,
        /// with the bytes of the named keys changed).
        var keys: [String: Int]
    }

    /// The names of the files this device keeps in the data folder, as its description says them. **Not a source any more**
    /// (docs/plans/omega-plan.md §5): every path comes from `DeviceFiles`, and a test pins the Envision's value here equal to it. It stays
    /// in the JSON, and is read, so an older build reads the same file.
    struct Files: Equatable {
        /// The profiles file (`ProfilesStore`): the profiles, their apps and the colour of each.
        var profiles: String
    }

    var targets: Targets?
    var mode: Mode?
    var heartbeat: Heartbeat?
    var lighting: Lighting?
    var keyTable: KeyTable?
    var files: Files?
    /// One line per section that was left out and why (empty for a good file).
    private(set) var problems: [String] = []

    static let empty = HardwareDescription()

    init(targets: Targets? = nil, mode: Mode? = nil, heartbeat: Heartbeat? = nil, lighting: Lighting? = nil,
         keyTable: KeyTable? = nil, files: Files? = nil) {
        self.targets = targets; self.mode = mode; self.heartbeat = heartbeat
        self.lighting = lighting; self.keyTable = keyTable; self.files = files
    }

    /// The profiles name the description gives, or nil when it gives none (there is no silent fallback to the Envision's name).
    var profilesFileName: String? { files?.profiles }

    // MARK: Reading

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    init(from decoder: Decoder) throws {
        self = .empty
        guard let c = try? decoder.container(keyedBy: Keys.self) else {
            problems.append("the hardware description is not an object")
            Self.log.error("the hardware description is not an object; the device has no controller channel features")
            return
        }
        func section<T: Decodable>(_ type: T.Type, _ key: Keys) -> T? {
            guard c.contains(key) else { return nil }
            if let v = try? c.decode(type, forKey: key) { return v }
            problems.append("\(key.rawValue): could not be read")
            return nil
        }
        if let t = section(RawTargets.self, .targets) {
            if let controller = t.controller.flatMap({ UInt8(exactly: $0) }), let receiver = t.receiver.flatMap({ UInt8(exactly: $0) }) {
                targets = Targets(controller: controller, receiver: receiver)
            } else { problems.append("targets: a target is missing or not a byte") }
        }
        if let m = section(RawMode.self, .mode) {
            if let p = m.property.flatMap({ UInt8(exactly: $0) }), let h = m.hardware.flatMap({ UInt32(exactly: $0) }),
               let s = m.software.flatMap({ UInt32(exactly: $0) }), h != s {
                mode = Mode(property: p, hardware: h, software: s)
            } else { problems.append("mode: property, hardware and software values must be given and differ") }
        }
        if let h = section(RawHeartbeat.self, .heartbeat) {
            let list = (h.targets ?? []).compactMap { UInt8(exactly: $0) }
            if let cmd = h.command.flatMap({ UInt8(exactly: $0) }), list.count == (h.targets ?? []).count,
               let every = h.intervalSeconds, every > 0 {
                heartbeat = Heartbeat(command: cmd, targets: list, intervalSeconds: every)
            } else { problems.append("heartbeat: command, targets and a positive interval are needed") }
        }
        if let l = section(RawLighting.self, .lighting) {
            if let resource = l.resource.flatMap({ UInt8(exactly: $0) }), let handle = l.handle.flatMap({ UInt8(exactly: $0) }),
               let leds = l.leds, leds > 0, leds * 3 <= Self.maxLightingBytes,
               let format = l.format, format == Lighting.planarRGB,
               let minByte = UInt8(exactly: l.minValue ?? 0) {
                lighting = Lighting(resource: resource, handle: handle, leds: leds, format: format, minValue: minByte)
            } else { problems.append("lighting: resource, handle, leds > 0 (fitting one frame), format planarRGB and minValue 0...255 are needed") }
        }
        if let k = section(RawKeyTable.self, .keyTable) {
            keyTable = Self.validated(k, problems: &problems)
        }
        if let f = section(RawFiles.self, .files) {
            // A plain file name in the data folder: no folder part, and it ends in `.json`.
            if let name = f.profiles, !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), name.hasSuffix(".json") {
                files = Files(profiles: name)
            } else { problems.append("files: profiles must be a plain file name ending in .json") }
        }
    }

    /// The most data one write frame holds (64 minus the report ID, the target and the 6 bytes of the write command).
    static let maxLightingBytes = BragiPacket.maxWriteData

    private static func validated(_ k: RawKeyTable, problems: inout [String]) -> KeyTable? {
        func fail(_ why: String) -> KeyTable? { problems.append("keyTable: \(why)"); return nil }
        guard let resource = k.resource.flatMap({ UInt8(exactly: $0) }), let handle = k.handle.flatMap({ UInt8(exactly: $0) }) else {
            return fail("resource and handle must be bytes")
        }
        guard let length = k.length, length > 1, length <= BragiPacket.maxWriteData else {
            return fail("length must be 2 ... \(BragiPacket.maxWriteData) (one frame)")
        }
        guard let keep = k.keep.flatMap({ UInt8(exactly: $0) }), let toApp = k.toApp.flatMap({ UInt8(exactly: $0) }), keep != toApp else {
            return fail("keep and toApp must be different bytes")
        }
        var keys: [String: Int] = [:]
        var used = Set<Int>()
        for (id, byte) in k.keys ?? [:] {
            guard !id.isEmpty else { return fail("a key has an empty id") }
            guard byte >= 0, byte < length else { return fail("key \(id) is outside bytes 0 ... \(length - 1)") }
            guard used.insert(byte).inserted else { return fail("two keys share byte \(byte)") }
            keys[id] = byte
        }
        return KeyTable(resource: resource, handle: handle, length: length, keep: keep, toApp: toApp, keys: keys)
    }

    private enum Keys: String, CodingKey { case targets, mode, heartbeat, lighting, keyTable, files }

    private struct RawTargets: Decodable {
        var controller: Int?
        var receiver: Int?
        private enum K: String, CodingKey { case controller, receiver }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            controller = (try? c.decodeIfPresent(Int.self, forKey: .controller)) ?? nil
            receiver = (try? c.decodeIfPresent(Int.self, forKey: .receiver)) ?? nil
        }
    }

    private struct RawMode: Decodable {
        var property: Int?
        var hardware: Int?
        var software: Int?
        private enum K: String, CodingKey { case property, hardware, software }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            property = (try? c.decodeIfPresent(Int.self, forKey: .property)) ?? nil
            hardware = (try? c.decodeIfPresent(Int.self, forKey: .hardware)) ?? nil
            software = (try? c.decodeIfPresent(Int.self, forKey: .software)) ?? nil
        }
    }

    private struct RawHeartbeat: Decodable {
        var command: Int?
        var targets: [Int]?
        var intervalSeconds: Double?
        private enum K: String, CodingKey { case command, targets, intervalSeconds }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            command = (try? c.decodeIfPresent(Int.self, forKey: .command)) ?? nil
            targets = (try? c.decodeIfPresent([Int].self, forKey: .targets)) ?? nil
            intervalSeconds = (try? c.decodeIfPresent(Double.self, forKey: .intervalSeconds)) ?? nil
        }
    }

    private struct RawLighting: Decodable {
        var resource: Int?
        var handle: Int?
        var leds: Int?
        var format: String?
        var minValue: Int?
        private enum K: String, CodingKey { case resource, handle, leds, format, minValue }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            resource = (try? c.decodeIfPresent(Int.self, forKey: .resource)) ?? nil
            handle = (try? c.decodeIfPresent(Int.self, forKey: .handle)) ?? nil
            leds = (try? c.decodeIfPresent(Int.self, forKey: .leds)) ?? nil
            format = (try? c.decodeIfPresent(String.self, forKey: .format)) ?? nil
            minValue = (try? c.decodeIfPresent(Int.self, forKey: .minValue)) ?? nil
        }
    }

    private struct RawFiles: Decodable {
        var profiles: String?
        private enum K: String, CodingKey { case profiles }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            profiles = (try? c.decodeIfPresent(String.self, forKey: .profiles)) ?? nil
        }
    }

    private struct RawKeyTable: Decodable {
        var resource: Int?
        var handle: Int?
        var length: Int?
        var keep: Int?
        var toApp: Int?
        var keys: [String: Int]?
        private enum K: String, CodingKey { case resource, handle, length, keep, toApp, keys }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            resource = (try? c.decodeIfPresent(Int.self, forKey: .resource)) ?? nil
            handle = (try? c.decodeIfPresent(Int.self, forKey: .handle)) ?? nil
            length = (try? c.decodeIfPresent(Int.self, forKey: .length)) ?? nil
            keep = (try? c.decodeIfPresent(Int.self, forKey: .keep)) ?? nil
            toApp = (try? c.decodeIfPresent(Int.self, forKey: .toApp)) ?? nil
            keys = (try? c.decodeIfPresent([String: Int].self, forKey: .keys)) ?? nil
        }
    }

    /// Reads a description from file contents; an unreadable file is an empty description, with a log line.
    static func decode(_ data: Data) -> HardwareDescription {
        let d = (try? JSONDecoder().decode(HardwareDescription.self, from: data)) ?? .empty
        for p in d.problems { log.error("hardware description: \(p, privacy: .public); that part is left out") }
        return d
    }

    /// The description bundled with the app, read once.
    static let bundled: HardwareDescription = {
        guard let url = Bundle.module.url(forResource: "envision-pro-hardware", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            log.error("envision-pro-hardware.json not found in the bundle; the device has no controller channel features")
            return .empty
        }
        return decode(data)
    }()
}

/// One LED's colour, a byte per channel.
struct LEDColor: Equatable, Codable, Sendable {
    var r: UInt8
    var g: UInt8
    var b: UInt8

    init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }

    /// `#rrggbb` (the `#` is optional); nil for anything else.
    init?(hex: String) {
        var s = Substring(hex)
        if s.hasPrefix("#") { s = s.dropFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(r: UInt8((v >> 16) & 0xFF), g: UInt8((v >> 8) & 0xFF), b: UInt8(v & 0xFF))
    }

    static let black = LEDColor(r: 0, g: 0, b: 0)
    static let white = LEDColor(r: 255, g: 255, b: 255)
}
