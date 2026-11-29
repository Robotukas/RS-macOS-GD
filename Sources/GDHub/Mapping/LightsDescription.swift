import Foundation
import os

/// What a device's lights are, read from a bundled description file (`Resources/envision-pro-lights.json`): which lights
/// there are, what drives each one, and the colours. Read only: it is never copied to the data folder and never written.
///
/// Nothing about the lights is built into code: the profile's read target and property, the button that steps it, the slots'
/// names and colours, the battery's levels and the list of lights all come from here (the Bragi channel that does the read is
/// still the device's own).
///
/// Lenient like the layout: `init(from:)` never throws. A part that cannot be read is left out (a light without an id, a
/// light whose id is repeated, a light on a view that does not exist), the rest is kept; a file that is not an object gives
/// an empty description, which has no lights.
struct LightsDescription: Equatable, Decodable {
    /// Where a light gets its colour. An unknown source is kept as `.unknown`: the light is listed and placed normally and is
    /// never lit.
    enum Source: Equatable {
        /// The controller's onboard profile slot.
        case profile
        /// The battery level.
        case battery
        /// Lit while the Mac's output is muted (the controller has no such light).
        case hostMute
        case unknown(String)

        init(_ raw: String) {
            switch raw {
            case "profile": self = .profile
            case "battery": self = .battery
            case "hostMute": self = .hostMute
            default: self = .unknown(raw)
            }
        }

        var raw: String {
            switch self {
            case .profile: return "profile"
            case .battery: return "battery"
            case .hostMute: return "hostMute"
            case .unknown(let s): return s
            }
        }
    }

    struct Slot: Equatable {
        var name: String
        /// `#rrggbb`.
        var color: String
    }

    struct Profile: Equatable {
        /// The Bragi target and property the active slot is read from; nil when the description does not say.
        var readTarget: Int?
        var readProperty: Int?
        /// The id of the button whose press steps the slot (the layout's control id).
        var button: String?
        /// Slot 0, 1, 2 ... in the order of the property's values.
        var slots: [Slot]
    }

    struct BatteryLevel: Equatable {
        /// The level applies from this percentage up (the list is read from the top, highest first).
        var atLeast: Int
        var name: String
        var color: String
        /// "fast" blinks; nil does not.
        var blink: String?
    }

    struct Light: Equatable, Identifiable {
        var id: String
        var name: String
        var source: Source
        var view: ControlLayout.Side
        /// A fixed colour (the Mute light's), for a source that has no colours of its own.
        var color: String?
        /// True when the controller really has this light (a physical LED); false for one the app only draws (the Mute
        /// light). Missing in the file means true.
        var onDevice: Bool = true
    }

    var profile: Profile?
    var batteryLevels: [BatteryLevel]
    var lights: [Light]

    static let empty = LightsDescription(profile: nil, batteryLevels: [], lights: [])

    /// Every light id starts with this, so no light can be taken for a control.
    static let idPrefix = "light."

    init(profile: Profile? = nil, batteryLevels: [BatteryLevel] = [], lights: [Light] = []) {
        self.profile = profile; self.batteryLevels = batteryLevels; self.lights = lights
    }

    func light(id: String) -> Light? { lights.first { $0.id == id } }

    /// The index of a light in the description (its order in the layout is 1000 + this).
    func index(of id: String) -> Int? { lights.firstIndex { $0.id == id } }

    // MARK: Reading

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    /// Never throws: whatever cannot be read is left out.
    init(from decoder: Decoder) throws {
        self = .empty
        guard let c = try? decoder.container(keyedBy: Keys.self) else {
            Self.log.error("the lights description is not an object; the device has no lights")
            return
        }
        if let p = try? c.decodeIfPresent(RawProfile.self, forKey: .profile) {
            let slots = p.slots.compactMap { $0.value }.enumerated().map { i, s in
                Slot(name: s.name ?? "Slot \(i + 1)", color: s.color ?? "#808080")
            }
            profile = Profile(readTarget: p.read?.target, readProperty: p.read?.property,
                              button: (p.button?.isEmpty ?? true) ? nil : p.button, slots: slots)
        }
        if let b = try? c.decodeIfPresent(RawBattery.self, forKey: .battery) {
            batteryLevels = b.levels.compactMap { $0.value }.compactMap { l in
                guard let at = l.atLeast, let color = l.color else { return nil }
                return BatteryLevel(atLeast: at, name: l.name ?? "", color: color, blink: l.blink)
            }
        }
        if let raw = try? c.decodeIfPresent([Tolerant<RawLight>].self, forKey: .lights) {
            var seen = Set<String>()
            for item in raw {
                guard let l = item.value, let id = l.id, id.hasPrefix(Self.idPrefix), id.count > Self.idPrefix.count,
                      let view = l.view.flatMap(ControlLayout.Side.init(rawValue:)) else {
                    Self.log.error("a light in the description has no usable id or view; it is left out")
                    continue
                }
                guard seen.insert(id).inserted else {
                    Self.log.error("a light id is repeated in the description; the later one is left out")
                    continue
                }
                lights.append(Light(id: id, name: (l.name?.isEmpty ?? true) ? id : l.name!, source: Source(l.source ?? ""),
                                    view: view, color: l.color, onDevice: l.onDevice ?? true))
            }
        }
    }

    private enum Keys: String, CodingKey { case profile, battery, lights }

    private struct Tolerant<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private struct RawProfile: Decodable {
        struct Read: Decodable {
            var target: Int?
            var property: Int?
            private enum K: String, CodingKey { case target, property }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                target = (try? c.decodeIfPresent(Int.self, forKey: .target)) ?? nil
                property = (try? c.decodeIfPresent(Int.self, forKey: .property)) ?? nil
            }
        }
        struct Slot: Decodable {
            var name: String?
            var color: String?
            private enum K: String, CodingKey { case name, color }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
                color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
            }
        }
        var read: Read?
        var button: String?
        var slots: [Tolerant<Slot>]
        private enum K: String, CodingKey { case read, button, slots }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            read = (try? c.decodeIfPresent(Read.self, forKey: .read)) ?? nil
            button = (try? c.decodeIfPresent(String.self, forKey: .button)) ?? nil
            slots = ((try? c.decodeIfPresent([Tolerant<Slot>].self, forKey: .slots)) ?? nil) ?? []
        }
    }

    private struct RawBattery: Decodable {
        struct Level: Decodable {
            var atLeast: Int?
            var name: String?
            var color: String?
            var blink: String?
            private enum K: String, CodingKey { case atLeast, name, color, blink }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                atLeast = (try? c.decodeIfPresent(Int.self, forKey: .atLeast)) ?? nil
                name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
                color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
                blink = (try? c.decodeIfPresent(String.self, forKey: .blink)) ?? nil
            }
        }
        var levels: [Tolerant<Level>]
        private enum K: String, CodingKey { case levels }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            levels = ((try? c.decodeIfPresent([Tolerant<Level>].self, forKey: .levels)) ?? nil) ?? []
        }
    }

    private struct RawLight: Decodable {
        var id: String?
        var name: String?
        var source: String?
        var view: String?
        var color: String?
        var onDevice: Bool?
        private enum K: String, CodingKey { case id, name, source, view, color, onDevice }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? nil
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
            source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? nil
            view = (try? c.decodeIfPresent(String.self, forKey: .view)) ?? nil
            color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
            onDevice = (try? c.decodeIfPresent(Bool.self, forKey: .onDevice)) ?? nil
        }
    }

    /// The lights the controller really has (`onDevice`), in the description's order.
    var onDeviceLights: [Light] { lights.filter(\.onDevice) }

    /// Reads a description from file contents; an unreadable file is an empty description (no lights), with a log line.
    static func decode(_ data: Data) -> LightsDescription {
        (try? JSONDecoder().decode(LightsDescription.self, from: data)) ?? .empty
    }

    /// The description bundled with the app, read once.
    static let bundled: LightsDescription = {
        guard let url = Bundle.module.url(forResource: "envision-pro-lights", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            log.error("envision-pro-lights.json not found in the bundle; the device has no lights")
            return .empty
        }
        return decode(data)
    }()
}
