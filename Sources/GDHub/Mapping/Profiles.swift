import Foundation

// The profiles model (docs/plans/app-profiles-plan.md, "P4: the profiles and the composer"). Foundation only: the app writes the
// profiles file and the engine reads it, so both processes compile this.

/// The bar colours a profile can have. A colour is an LED value `#RRGGBB`, not a screen colour: the screen green #39C16C showed as cyan on
/// the controller's LEDs (row 21, 2026-11-30), so Green is pure green.
enum ProfileColours {
    static let green = "#00FF00"

    /// The colours with a name, in the order a new profile takes them (the next free one).
    static let palette: [(name: String, hex: String)] = [
        ("Green", green), ("Blue", "#0000FF"), ("Red", "#FF0000"), ("Yellow", "#FFFF00"),
        ("Magenta", "#FF00FF"), ("Cyan", "#00FFFF"), ("Orange", "#FF8000"), ("White", "#FFFFFF"),
    ]

    /// `#RRGGBB` in capitals for any `#rrggbb` (the `#` optional), or nil.
    static func normalised(_ hex: String) -> String? {
        guard let c = LEDColor(hex: hex.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return String(format: "#%02X%02X%02X", c.r, c.g, c.b)
    }

    /// The colour's name for the screens, or its hex when it has none.
    static func name(forHex hex: String) -> String {
        let n = normalised(hex) ?? hex
        return palette.first { $0.hex == n }?.name ?? n
    }
}

/// One profile: a name, a bar colour and the outputs, and nothing else. The learned bindings (`buttons`, `sticks`, `physicalBits`)
/// stay shared in the mapping file.
struct Profile: Equatable, Sendable, Codable {
    var id: String
    var name: String
    /// `#RRGGBB`, the LED value.
    var colour: String
    /// Control id -> what it sends, as `ControlMapping.outputs` holds them: only remappable controls, `.builtIn` only where it is
    /// valid, never an entry equal to the control's default. Stored as `ControlOutput.string`, so every output the mapping can say
    /// (and the ones keyboard and mouse add later) goes through the same text.
    var outputs: [String: ControlOutput]
    /// The folder the profile sits in (`ProfilesFile.folders`); nil = at the top level. The engine ignores it. An id that names no folder reads as
    /// the top level (`ProfilesFile` fixes it when it is made).
    var folder: String?
    /// The id of the controller the profile was created for (docs/plans/omega-plan.md §5, V3-Q2: "each profile belongs to the controller it was
    /// created for"). nil = the Envision, so every profile of today's file is the Envision's and an older build reads the same entries. It is
    /// written only when it is another controller's (`Profile.encode`), so a file with no profile of another controller keeps its bytes.
    /// Never "envision-pro" itself: the initialisers turn that into nil.
    var device: String?
    /// What the controller's touchpad does while this profile is in force (docs/plans/omega-plan.md, O7d): the mode, pointer speed, tap to click,
    /// two-finger scroll and natural scrolling. nil = the standard settings (`TouchSettings.standard`: Trackpad). It is written only when it differs
    /// from them and only for another controller's profile, so the Envision's file keeps its bytes; an older build ignores the field when it reads
    /// and drops it at its next save of the library.
    var touch: TouchSettings?
    /// The Button Shifter layers (docs/plans/omega-plan.md, O7e): layer n (1...8) -> control id -> what the control sends while Button Shifter n is the layer
    /// on (the control that holds `.shifter(n)` in `outputs`). A control with no entry in a layer sends what it sends in Base ("As in Base"). Written only
    /// when there is a layer pick and only for another controller's profile whose description has Button Shifters (`ControlSet.buttonShifters`), as
    /// `"layers": {"1": {"y": "key:7:20"}}`, so the Envision's file keeps its bytes. An older build ignores the field when it reads (and drops the
    /// `shifter:n` picks it does not know, so the buttons that were shifters send what the controller sends) and loses both at its next save of the library.
    /// A layer whose shifter has been taken away keeps its picks (they come back when a button is made that shifter again) and does nothing meanwhile.
    var layers: [Int: [String: ControlOutput]]
    /// The zones of the TrackPad Shifters (docs/plans/omega-plan.md, O7f; mockup E v2): control id -> its zones. A control that holds `.trackpadShifter` in
    /// `outputs` turns the touchpad into these zones while it is held. Written only when there is a zone set and only for another controller's profile whose
    /// description has TrackPad Shifters (`ControlSet.hasTrackpadShifters`), as `"zones": {"sax_left": {"zones": [{"x": 0, "y": 0, "w": 0.5, "h": 0.5,
    /// "out": "key:7:20"}]}}` (`"show": false` only when the owner turned the strip off), so the Envision's file keeps its bytes. An older build ignores the
    /// field when it reads (and drops the `shifter:pad` picks it does not know, so the buttons that were TrackPad Shifters send what the controller sends)
    /// and loses both at its next save of the library. A set whose control is no longer a TrackPad Shifter is kept (it comes back when a button is made one
    /// again) and does nothing meanwhile.
    var zones: [String: TrackpadZoneSet]

    init(id: String = UUID().uuidString, name: String, colour: String = ProfileColours.green, outputs: [String: ControlOutput] = [:],
         folder: String? = nil, device: String? = nil, touch: TouchSettings? = nil, layers: [Int: [String: ControlOutput]] = [:],
         zones: [String: TrackpadZoneSet] = [:]) {
        self.id = id
        self.name = name
        self.colour = ProfileColours.normalised(colour) ?? ProfileColours.green
        let owner = Self.stored(device: device)
        self.device = owner
        self.outputs = Self.normalised(outputs, owner: owner)
        self.folder = folder
        self.touch = Self.stored(touch: touch, owner: owner)
        self.layers = Self.normalised(layers: layers, owner: owner)
        self.zones = Self.normalised(zones: zones, owner: owner)
    }

    /// What is stored of the TrackPad Shifters' zones: only for a controller that has them, only for a control that can be one, and each set as
    /// `TrackpadZoneRules.normalised` keeps it. A set with no zone and the default setting is no set.
    static func normalised(zones: [String: TrackpadZoneSet], owner: String?, extraControls: Set<String>? = nil,
                           ownDefaults: [String: ControlOutput]? = nil) -> [String: TrackpadZoneSet] {
        guard ControlSet.hasTrackpadShifters(of: owner) else { return [:] }
        var out: [String: TrackpadZoneSet] = [:]
        for (id, set) in zones where ControlSet.acceptsTrackpadShifter(id, owner: owner, extraControls: extraControls, ownDefaults: ownDefaults) {
            let kept = TrackpadZoneRules.normalised(set)
            if !kept.isEmpty || !kept.showOnScreen { out[id] = kept }
        }
        return out
    }

    /// What is stored of the layers: only what the controller's description allows (`ControlSet.acceptsInLayer`), in layers 1...its Button Shifters, and
    /// nothing for the Envision's profile.
    static func normalised(layers: [Int: [String: ControlOutput]], owner: String?, extraControls: Set<String>? = nil,
                           ownDefaults: [String: ControlOutput]? = nil, shifters: Int? = nil) -> [Int: [String: ControlOutput]] {
        guard owner != nil else { return [:] }
        let count = shifters ?? ControlSet.buttonShifters(of: owner)
        var out: [Int: [String: ControlOutput]] = [:]
        for (n, picks) in layers where n >= 1 && n <= count {
            let kept = picks.filter { id, o in
                ControlSet.acceptsInLayer(o, for: id, owner: owner, extraControls: extraControls, ownDefaults: ownDefaults)
            }
            if !kept.isEmpty { out[n] = kept }
        }
        return out
    }

    /// What is stored of touch settings: nothing for the Envision's profile (it has no touchpad) and nothing for the standard ones.
    static func stored(touch: TouchSettings?, owner: String?) -> TouchSettings? {
        guard owner != nil, let touch, !touch.isStandard else { return nil }
        return touch
    }

    /// The settings in force: the profile's, else the standard ones.
    var touchSettings: TouchSettings { touch ?? .standard }

    /// The controller this profile belongs to, as an id (the Envision's when none is stored).
    var ownerID: String { device ?? DeviceRegistry.envisionID }

    /// What is stored for an owner: nil for the Envision (and for an empty id), the id otherwise.
    static func stored(device: String?) -> String? {
        guard let device, !device.isEmpty, device != DeviceRegistry.envisionID else { return nil }
        return device
    }

    /// The outputs as the mapping would keep them (`ControlMapping.setOutput` drops what it cannot hold), against the control set of the
    /// controller `owner` (nil = the Envision): a control only that controller has (an Omega-only output such as the touchpad, named by its
    /// description's `extraControls`) is kept the way a control of the Envision is, not dropped.
    static func normalised(_ outputs: [String: ControlOutput], owner: String? = nil, extraControls: Set<String>? = nil,
                           ownDefaults: [String: ControlOutput]? = nil) -> [String: ControlOutput] {
        let extra = extraControls ?? ControlSet.extraControls(of: owner)
        let ownFunction = ControlSet.ownFunctionControls(of: owner)
        let defaults = ownDefaults ?? ControlSet.ownDefaults(of: owner)
        var m = ControlMapping()
        var own: [String: ControlOutput] = [:]
        for (id, o) in outputs {
            if let d = defaults[id] {
                // A touchpad half: any pick but the stick choices and the built-in function; one equal to what it sends anyway is no remap.
                if ControlSet.acceptsOnOwnDefaultControl(o), o != d { own[id] = o }
            } else if ownFunction.contains(id) {
                if ControlSet.acceptsOnOwnFunctionControl(o) { own[id] = o }
            } else if extra.contains(id) {
                if ControlSet.acceptsOnExtraControl(o) { own[id] = o }
            } else {
                m.setOutput(o, for: id)
            }
        }
        var out = own.isEmpty ? m.outputs : m.outputs.merging(own) { a, _ in a }
        // A Button Shifter (O7e): only where the controller has that many, and one control for each (the smaller id keeps it in a hand-made file).
        let count = ControlSet.buttonShifters(of: owner)
        var taken = Set<Int>()
        for id in out.keys.sorted() {
            guard let n = out[id]?.shifterNumber else { continue }
            if n > count || !taken.insert(n).inserted { out[id] = nil }
        }
        // A TrackPad Shifter (O7f): only on a controller that has them, and only on a control that can be one.
        for (id, o) in out where o == .trackpadShifter {
            if !ControlSet.acceptsTrackpadShifter(id, owner: owner, extraControls: extra, ownDefaults: defaults) { out[id] = nil }
        }
        return out
    }

    /// `outputs` with control `id` made Button Shifter `n`: a control that held `n` loses it (one control for each, so assigning it elsewhere moves
    /// it), and `id` takes its place. The layers' picks of `id` are removed by `ProfilesFile.assignShifter`.
    static func outputs(assigningShifter n: Int, to id: String, in outputs: [String: ControlOutput]) -> [String: ControlOutput] {
        var out = outputs.filter { $0.value != .shifter(n) }
        out[id] = .shifter(n)
        return out
    }

    /// What the engine reports and the screens show of it.
    var readout: ProfileReadout { ProfileReadout(id: id, name: name, colour: colour) }

    private enum CodingKeys: String, CodingKey { case id, name, colour, outputs, folder, device, touch, layers, zones }

    /// The file's form of a zone set: `{"zones": [...], "show": false}`, `show` only when the strip is off.
    private struct ZoneSetFile: Codable {
        var zones: [ZoneFile]
        var show: Bool?
    }

    private struct ZoneFile: Codable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var out: String
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        guard !id.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "a profile has an empty id") }
        self.id = id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Profile"
        let rawColour = (try? c.decodeIfPresent(String.self, forKey: .colour)) ?? nil
        colour = rawColour.flatMap(ProfileColours.normalised) ?? ProfileColours.green
        var found: [String: ControlOutput] = [:]
        if let raw = (try? c.decodeIfPresent([String: String].self, forKey: .outputs)) ?? nil {
            for (control, text) in raw {
                guard let o = ControlOutput(string: text) else {
                    print("Profile: dropped output for \"\(control)\": not a known value.")
                    continue
                }
                found[control] = o
            }
        }
        device = Self.stored(device: (try? c.decodeIfPresent(String.self, forKey: .device)) ?? nil)
        outputs = Self.normalised(found, owner: device)
        folder = ((try? c.decodeIfPresent(String.self, forKey: .folder)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
        touch = Self.stored(touch: (try? c.decodeIfPresent(TouchSettings.self, forKey: .touch)) ?? nil, owner: device)
        var foundLayers: [Int: [String: ControlOutput]] = [:]
        if let raw = (try? c.decodeIfPresent([String: [String: String]].self, forKey: .layers)) ?? nil {
            for (key, picks) in raw {
                guard let n = Int(key), key == String(n) else { print("Profile: dropped layer \"\(key)\": not a number."); continue }
                for (control, text) in picks {
                    guard let o = ControlOutput(string: text) else { print("Profile: dropped layer \(n) output for \"\(control)\": not a known value."); continue }
                    foundLayers[n, default: [:]][control] = o
                }
            }
        }
        layers = Self.normalised(layers: foundLayers, owner: device)
        var foundZones: [String: TrackpadZoneSet] = [:]
        if let raw = (try? c.decodeIfPresent([String: ZoneSetFile].self, forKey: .zones)) ?? nil {
            for (control, file) in raw {
                var zones: [TrackpadZone] = []
                for z in file.zones {
                    guard let o = ControlOutput(string: z.out) else { print("Profile: dropped a zone of \"\(control)\": its output is not a known value."); continue }
                    zones.append(TrackpadZone(x: z.x, y: z.y, w: z.w, h: z.h, pick: o))
                }
                foundZones[control] = TrackpadZoneSet(zones: zones, showOnScreen: file.show ?? true)
            }
        }
        zones = Self.normalised(zones: foundZones, owner: device)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(colour, forKey: .colour)
        try c.encode(outputs.mapValues(\.string), forKey: .outputs)
        try c.encodeIfPresent(folder, forKey: .folder)         // left out at the top level: a file without folders keeps its bytes
        try c.encodeIfPresent(device, forKey: .device)         // left out for the Envision's: a file with none of another controller's keeps its bytes
        try c.encodeIfPresent(Self.stored(touch: touch, owner: device), forKey: .touch)     // left out unless it differs from the standard ones
        // Left out unless a layer has a pick: a profile with no layers keeps its bytes. Layer numbers are text keys, as JSON has no other.
        let stored = Self.normalised(layers: layers, owner: device)
        if !stored.isEmpty {
            var raw: [String: [String: String]] = [:]
            for (n, picks) in stored { raw[String(n)] = picks.mapValues(\.string) }
            try c.encode(raw, forKey: .layers)
        }
        // Left out unless a TrackPad Shifter has zones (or its strip is off): a profile with none keeps its bytes.
        let storedZones = Self.normalised(zones: zones, owner: device)
        if !storedZones.isEmpty {
            var raw: [String: ZoneSetFile] = [:]
            for (control, set) in storedZones {
                raw[control] = ZoneSetFile(zones: set.zones.map { ZoneFile(x: $0.x, y: $0.y, w: $0.w, h: $0.h, out: $0.pick.string) },
                                           show: set.showOnScreen ? nil : false)
            }
            try c.encode(raw, forKey: .zones)
        }
    }
}

/// The control ids a controller's profiles may hold an output for, beyond the Envision's (`ControlMapping`'s lists). An Omega-only control
/// (the touchpad) is named by its description's `extraControls`; until a controller names any, its set is the Envision's (the ids are reused
/// by role, docs/plans/omega-plan.md §6).
enum ControlSet {
    /// The extra control ids of controller `owner` (nil = the Envision: none).
    static func extraControls(of owner: String?, descriptions: [DeviceDescription] = DeviceRegistry.all) -> Set<String> {
        guard let owner = Profile.stored(device: owner) else { return [] }
        return Set(descriptions.first { $0.id == owner }?.extraControls ?? [])
    }

    /// The controls of controller `owner` that send their own function until mapped (its description's `ownFunctionControls`, and its learnable
    /// controls once they have a key: a profile keeps a pick for them whether or not a key is learned now, since the pick belongs to the control,
    /// not to the key; nil = the Envision: none beyond `ControlMapping.builtInIDs`).
    static func ownFunctionControls(of owner: String?, descriptions: [DeviceDescription] = DeviceRegistry.all) -> Set<String> {
        guard let owner = Profile.stored(device: owner) else { return [] }
        return descriptions.first { $0.id == owner }?.keyControls ?? []
    }

    /// The controls of controller `owner` that send a pad output of their own until mapped (its description's touchpad halves, O7c): id -> that
    /// output. Nil owner (the Envision): none.
    static func ownDefaults(of owner: String?, descriptions: [DeviceDescription] = DeviceRegistry.all) -> [String: ControlOutput] {
        guard let owner = Profile.stored(device: owner) else { return [:] }
        return descriptions.first { $0.id == owner }?.ownDefaultOutputs ?? [:]
    }

    /// How many Button Shifters controller `owner` has (its description's `capabilities.buttonShifters`; nil = the Envision: none).
    static func buttonShifters(of owner: String?, descriptions: [DeviceDescription] = DeviceRegistry.all) -> Int {
        guard let owner = Profile.stored(device: owner) else { return 0 }
        return descriptions.first { $0.id == owner }?.buttonShifters ?? 0
    }

    /// May control `id` of controller `owner` hold `output` in a Button Shifter layer (O7e)? The Base rules, except that a layer holds no
    /// Button Shifter (a shifter is one in Base only and stays one in every layer) and no `.builtIn` ("As in Base" is the absence of an entry);
    /// a stick takes its choices and `.nothing` (the pad's stick, when Base gave it to the pointer); the touchpad's halves take what a button does.
    static func acceptsInLayer(_ output: ControlOutput, for id: String, owner: String?, extraControls: Set<String>? = nil,
                               ownDefaults: [String: ControlOutput]? = nil) -> Bool {
        switch output {
        case .shifter, .trackpadShifter, .builtIn: return false
        default: break
        }
        if ControlMapping.stickIDs.contains(id) {
            switch output {
            case .pointer, .stickKeys, .nothing: return true
            default: return false
            }
        }
        if output.isStickOnly { return false }
        let defaults = ownDefaults ?? Self.ownDefaults(of: owner)
        if defaults[id] != nil { return true }
        if Self.ownFunctionControls(of: owner).contains(id) { return true }
        if (extraControls ?? Self.extraControls(of: owner)).contains(id) { return output != .nothing }
        return ControlMapping.remappableIDs.contains(id)
    }

    /// A control with a default output of its own takes the pad's outputs, Nothing, keys, mouse buttons, wheel steps (it is mapped, so what it sent
    /// is off): no stick choice, no Button Shifter, and not `.builtIn`.
    static func acceptsOnOwnDefaultControl(_ output: ControlOutput) -> Bool {
        switch output {
        case .pointer, .stickKeys, .builtIn, .shifter, .trackpadShifter: return false
        default: return true
        }
    }

    /// A control with its own function takes the pad's outputs, keys, mouse buttons, wheel steps and Nothing (it is mapped, so its own function is
    /// off): no stick choice, and not `.builtIn` (that is "as the controller sends it", which is the absence of an entry).
    static func acceptsOnOwnFunctionControl(_ output: ControlOutput) -> Bool {
        switch output {
        case .pointer, .stickKeys, .builtIn: return false
        default: return true
        }
    }

    /// An extra control takes the pad's outputs, keys, mouse buttons and wheel steps: no stick choice, no built-in function, no Button Shifter, and not
    /// `.nothing` (its default, as for any control: it is not stored).
    static func acceptsOnExtraControl(_ output: ControlOutput) -> Bool {
        switch output {
        case .pointer, .stickKeys, .builtIn, .nothing, .shifter, .trackpadShifter: return false
        default: return true
        }
    }
}

/// What the engine says of the active profile (its controller status), and what the screens show.
struct ProfileReadout: Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// `#RRGGBB`: the colour the hold's bar shows.
    var colour: String
}

/// How an app in front is recognised (matched by bundle id, else by executable path; the name is for the screens).
struct AppMatch: Codable, Equatable, Sendable {
    var bundleID: String?
    var path: String?
    var name: String?

    /// True when `app` is this one: by bundle id when both sides have one, else by path (the `.app` folder, or the executable of a program
    /// that is not in a bundle).
    func matches(_ app: FrontApp) -> Bool {
        if let b = bundleID, !b.isEmpty, let ab = app.bundleID { return b == ab }
        if let p = path, !p.isEmpty, let ap = app.path { return p == ap }
        return false
    }
}

/// The app that has the front window, as the engine sees it (`FrontAppWatcher`): its bundle id when it is in an `.app` bundle, the path of
/// that bundle (else of the executable), and a name for the screens.
struct FrontApp: Equatable, Sendable {
    var bundleID: String?
    var path: String?
    var name: String?

    /// What the engine says of it in its status (the path stays in the engine).
    var readout: FrontAppReadout { FrontAppReadout(bundleID: bundleID, name: name) }
}

/// What the engine's status says of the app in front: bundle id (nil for a program that is not in a bundle) and name.
struct FrontAppReadout: Codable, Equatable, Sendable {
    var bundleID: String?
    var name: String?
}

/// A folder of the profiles library (docs/plans/app-profiles-plan.md, "UI": folders and subfolders, any depth). The engine ignores folders: they
/// only organise the screens' list.
struct ProfileFolder: Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// The folder it sits in; nil = at the top level.
    var parent: String?

    init(id: String = UUID().uuidString, name: String, parent: String? = nil) {
        self.id = id
        self.name = name
        self.parent = parent
    }

    private enum CodingKeys: String, CodingKey { case id, name, parent }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        guard !id.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "a folder has an empty id") }
        self.id = id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Folder"
        parent = ((try? c.decodeIfPresent(String.self, forKey: .parent)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(parent, forKey: .parent)
    }
}

/// One thing in a folder (or at the top level), for the library's list.
enum ProfileTreeItem: Equatable, Sendable {
    case folder(ProfileFolder)
    case app(ProfileApp)
    case profile(Profile)
}

/// One app with its own list of profiles (position 1, 2, 3 ... is what Profile + G1...G5 jumps to).
struct ProfileApp: Codable, Equatable, Sendable {
    var match: AppMatch
    var profiles: [String]
    /// The folder the app's entry sits in (`ProfilesFile.folders`: the library holds games and profiles alike); nil = at the top level. The engine
    /// ignores it. An id that names no folder reads as the top level.
    var folder: String?

    init(match: AppMatch, profiles: [String], folder: String? = nil) {
        self.match = match
        self.profiles = profiles
        self.folder = folder
    }

    private enum CodingKeys: String, CodingKey { case match, profiles, folder }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        match = try c.decode(AppMatch.self, forKey: .match)
        profiles = try c.decode([String].self, forKey: .profiles)
        folder = ((try? c.decodeIfPresent(String.self, forKey: .folder)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(match, forKey: .match)
        try c.encode(profiles, forKey: .profiles)
        try c.encodeIfPresent(folder, forKey: .folder)         // left out at the top level: a file without folders keeps its bytes
    }

    /// What the state file calls this app (`ProfilesState.lastUsed`): its bundle id, else its path.
    var key: String { match.bundleID ?? match.path ?? match.name ?? "" }
}

/// `envision-pro-profiles.json` (schema 1): the profiles, the apps with their own lists, and the list every other app uses.
struct ProfilesFile: Equatable, Sendable, Codable {
    static let schema = 1

    var profiles: [Profile]
    var apps: [ProfileApp]
    /// The profiles of every app that has no entry in `apps`.
    var otherApps: [String]
    /// The library's folders (the owner, 2026-12-01: "allow to organise profiles with Folder and subfolder structure"). Additive: a file without
    /// them has every profile at the top level.
    var folders: [ProfileFolder]

    init(profiles: [Profile], apps: [ProfileApp] = [], otherApps: [String], folders: [ProfileFolder] = []) {
        self.profiles = profiles
        self.apps = apps
        self.otherApps = otherApps
        self.folders = folders
        normalise()
    }

    /// The first launch with profiles: "Default" holds the mapping's outputs (today's remaps, unchanged), colour Green, for every app.
    /// The mapping file keeps its meaning; nothing is taken out of it.
    static func migrated(from mapping: ControlMapping, id: String = UUID().uuidString, device: String? = nil) -> ProfilesFile {
        let d = Profile(id: id, name: "Default", colour: ProfileColours.green, outputs: mapping.outputs, device: device)
        return ProfilesFile(profiles: [d], apps: [], otherApps: [d.id])
    }

    /// The Default a controller runs while it owns no profile of the library: made in memory from `mapping`, in a view that carries the library's
    /// folders like `view(for:)` does. A view with none would make `replacingView` read every folder as taken away (2026-12-08: the Omega's first
    /// profile wiped the folders of the whole library). `library` is nil while there is no file.
    static func inMemoryDefault(from mapping: ControlMapping, id: String = UUID().uuidString, device: String? = nil,
                                in library: ProfilesFile?) -> ProfilesFile {
        var file = migrated(from: mapping, id: id, device: device)
        file.folders = library?.folders ?? []
        return file
    }

    func profile(id: String?) -> Profile? { id.flatMap { id in profiles.first { $0.id == id } } }

    /// The profile an app with no list of its own starts on: the first of `otherApps`.
    var defaultProfile: Profile { profile(id: otherApps.first) ?? profiles.first ?? Profile(id: "default", name: "Default") }

    /// `id`'s profile, or the default one when `id` is nil or names none.
    func active(id: String?) -> Profile { profile(id: id) ?? defaultProfile }

    /// Replaces the outputs of profile `id`; false when there is no such profile.
    @discardableResult
    mutating func setOutputs(_ outputs: [String: ControlOutput], for id: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles[i].outputs = Profile.normalised(outputs, owner: profiles[i].device)
        return true
    }

    /// Replaces the touch settings of profile `id`; false when there is no such profile or it belongs to a controller without a touchpad (the
    /// Envision's: nothing is stored there).
    @discardableResult
    mutating func setTouch(_ touch: TouchSettings, for id: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }), profiles[i].device != nil else { return false }
        profiles[i].touch = Profile.stored(touch: touch, owner: profiles[i].device)
        return true
    }

    /// Replaces the layers of profile `id` (what the controller's description allows is kept); false when there is no such profile or it is the
    /// Envision's (nothing is stored there).
    @discardableResult
    mutating func setLayers(_ layers: [Int: [String: ControlOutput]], for id: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }), profiles[i].device != nil else { return false }
        profiles[i].layers = Profile.normalised(layers: layers, owner: profiles[i].device)
        return true
    }

    /// Makes control `id` Button Shifter `n` in profile `profile`: the control that was `n` loses it, `id` loses its own pick and its picks in every
    /// layer (it sends nothing in any of them). False when there is no such profile or its controller has fewer than `n` Button Shifters.
    @discardableResult
    mutating func assignShifter(_ n: Int, to id: String, in profile: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == profile }), n >= 1, n <= ControlSet.buttonShifters(of: profiles[i].device) else { return false }
        let outputs = Profile.normalised(Profile.outputs(assigningShifter: n, to: id, in: profiles[i].outputs), owner: profiles[i].device)
        guard outputs[id] == .shifter(n) else { return false }              // a stick, the touchpad's halves, an unknown control: nothing changes
        profiles[i].outputs = outputs
        var layers = profiles[i].layers
        for k in layers.keys { layers[k]?[id] = nil }
        profiles[i].layers = Profile.normalised(layers: layers, owner: profiles[i].device)
        return true
    }

    /// Makes control `id` a TrackPad Shifter in profile `profile` (O7f): `id` loses its own pick and its picks in every Button Shifter layer (it sends nothing
    /// in any of them); the zones it had are kept, and a new one starts with no zones. Any number of controls may be TrackPad Shifters. False when there is no
    /// such profile, its controller has no TrackPad Shifters, or `id` cannot be one (a stick, the touchpad's halves, an unknown control).
    @discardableResult
    mutating func assignTrackpadShifter(to id: String, in profile: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == profile }) else { return false }
        var outputs = profiles[i].outputs
        outputs[id] = .trackpadShifter
        let kept = Profile.normalised(outputs, owner: profiles[i].device)
        guard kept[id] == .trackpadShifter else { return false }
        profiles[i].outputs = kept
        var layers = profiles[i].layers
        for k in layers.keys { layers[k]?[id] = nil }
        profiles[i].layers = Profile.normalised(layers: layers, owner: profiles[i].device)
        return true
    }

    /// Replaces the zone set of TrackPad Shifter `control` in profile `profile` (what the rules allow is kept). False when there is no such profile, its
    /// controller has no TrackPad Shifters or the control cannot be one. An empty set with the default setting removes the entry.
    @discardableResult
    mutating func setZones(_ set: TrackpadZoneSet, of control: String, in profile: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == profile }),
              ControlSet.acceptsTrackpadShifter(control, owner: profiles[i].device) else { return false }
        var zones = profiles[i].zones
        zones[control] = set
        profiles[i].zones = Profile.normalised(zones: zones, owner: profiles[i].device)
        return true
    }

    // MARK: One library, a view per controller (docs/plans/omega-plan.md §5, V3-Q2)

    /// The controllers that own a profile of this file (the Envision's id when a profile names none).
    var owners: Set<String> { Set(profiles.map(\.ownerID)) }

    /// What controller `device` sees of the library: its own profiles only, the app lists and `otherApps` cut to them, the folders as they are.
    /// The file itself when every profile is `device`'s (so the Envision's view of today's file is the file, exactly); nil when `device` owns
    /// no profile (the controller then runs its Default, made in memory).
    func view(for device: String) -> ProfilesFile? {
        let owner = Profile.stored(device: device)
        let mine = profiles.filter { $0.device == owner }
        guard !mine.isEmpty else { return nil }
        if mine.count == profiles.count { return self }
        let ids = Set(mine.map(\.id))
        let cutApps: [ProfileApp] = apps.compactMap { app in
            var a = app
            a.profiles = a.profiles.filter { ids.contains($0) }
            return a.profiles.isEmpty ? nil : a
        }
        return ProfilesFile(profiles: mine, apps: cutApps, otherApps: otherApps.filter { ids.contains($0) }, folders: folders)
    }

    /// The library after controller `device` has changed its view of it (`edited`, made from `view(for: device)`): the profiles of every other
    /// controller are kept as they were, with their places in the app lists and in `otherApps`; `device`'s own take the new ones. With no
    /// profile of another controller in the file the result is `edited` itself (the Envision's file keeps its bytes). `base` is the view `edited` was
    /// made from, when the caller still has it: it says which folders the view had (see the rule below).
    func replacingView(of device: String, with edited: ProfilesFile, from base: ProfilesFile? = nil) -> ProfilesFile {
        let owner = Profile.stored(device: device)
        let others = profiles.filter { $0.device != owner }
        guard !others.isEmpty else { return edited }
        let otherIDs = Set(others.map(\.id))
        let known = Set(profiles.map(\.id))
        // The rule for folders: a folder is taken away only by a view that HAD it (it is in `base`, the view the edit started from) and no longer
        // has it; a folder the view never had (made without the library's folders, or by another page after the view was read) is never removed
        // by it. With no `base` every folder of the library counts as had (a view from `view(for:)` carries them all). What was in a taken-away
        // folder moves up, other controllers' profiles included: the controller removed the folder on purpose, and no profile is lost.
        let editedIDs = Set(edited.folders.map(\.id))
        let had = Set((base?.folders ?? folders).map(\.id))
        let mergedFolders = edited.folders + folders.filter { !editedIDs.contains($0.id) && !had.contains($0.id) }
        let folderIDs = Set(mergedFolders.map(\.id))
        // A folder the controller took away: what was in it moves up, as `deleteFolder` does for its own profiles.
        func surviving(_ folder: String?) -> String? {
            var at = folder
            var steps = 0
            while let f = at, !folderIDs.contains(f), steps <= folders.count { at = self.folder(id: f)?.parent; steps += 1 }
            return at.flatMap { folderIDs.contains($0) ? $0 : nil }
        }
        var merged: [Profile] = []
        for p in profiles {
            if p.device != owner { var q = p; q.folder = surviving(q.folder); merged.append(q) }
            else if let e = edited.profile(id: p.id) { merged.append(e) }
        }
        merged += edited.profiles.filter { !known.contains($0.id) }
        // Lists: the controller's entries fill the places its own entries had, in its order; the rest are appended; the other controllers'
        // entries stay where they were.
        func mix(_ old: [String], _ new: [String]) -> [String] {
            var fresh = new.makeIterator()
            var out: [String] = []
            for id in old {
                if otherIDs.contains(id) || !known.contains(id) { out.append(id) } else if let n = fresh.next() { out.append(n) }
            }
            while let n = fresh.next() { out.append(n) }
            return out
        }
        var mergedApps: [ProfileApp] = []
        for old in apps {
            if let e = edited.apps.first(where: { $0.key == old.key }) {
                var a = e
                a.profiles = mix(old.profiles, e.profiles)
                mergedApps.append(a)
            } else {
                var a = old
                a.profiles = old.profiles.filter { otherIDs.contains($0) }        // the controller's own entry for this app is gone
                a.folder = surviving(a.folder)
                if !a.profiles.isEmpty { mergedApps.append(a) }
            }
        }
        mergedApps += edited.apps.filter { e in !apps.contains { $0.key == e.key } }
        return ProfilesFile(profiles: merged, apps: mergedApps, otherApps: mix(otherApps, edited.otherApps), folders: mergedFolders)
    }

    // MARK: Folders (the library's tree; the engine ignores them)

    func folder(id: String?) -> ProfileFolder? { id.flatMap { id in folders.first { $0.id == id } } }

    /// The folders directly in `parent` (nil = the top level), in file order.
    func folders(in parent: String?) -> [ProfileFolder] { folders.filter { $0.parent == parent } }

    /// The profiles directly in `folder` (nil = the top level), in file order.
    func profiles(in folder: String?) -> [Profile] { profiles.filter { $0.folder == folder } }

    /// The apps' entries directly in `folder` (nil = the top level), in file order.
    func apps(in folder: String?) -> [ProfileApp] { apps.filter { $0.folder == folder } }

    /// What is directly in `folder` (nil = the top level), in order: its subfolders first, then its apps, then its profiles, each in file order.
    func children(of folder: String?) -> [ProfileTreeItem] {
        folders(in: folder).map(ProfileTreeItem.folder) + apps(in: folder).map(ProfileTreeItem.app) + profiles(in: folder).map(ProfileTreeItem.profile)
    }

    /// The folders from the top level down to `id` (empty for the top level or an id that names none).
    func path(to id: String?) -> [ProfileFolder] {
        var out: [ProfileFolder] = []
        var at = folder(id: id)
        while let f = at, out.count <= folders.count {
            out.insert(f, at: 0)
            at = folder(id: f.parent)
        }
        return out
    }

    /// True when `id` is `ancestor` or sits somewhere below it.
    func isInside(_ id: String?, of ancestor: String) -> Bool { path(to: id).contains { $0.id == ancestor } }

    /// Makes a folder in `parent` (nil = the top level); nil when `parent` names no folder or the name is empty. `id` is for tests.
    @discardableResult
    mutating func createFolder(name: String, in parent: String? = nil, id: String = UUID().uuidString) -> ProfileFolder? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !id.isEmpty, folder(id: id) == nil else { return nil }
        if let parent, folder(id: parent) == nil { return nil }
        let f = ProfileFolder(id: id, name: clean, parent: parent)
        folders.append(f)
        return f
    }

    /// False when there is no such folder or the name is empty.
    @discardableResult
    mutating func renameFolder(id: String, to name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return false }
        folders[i].name = clean
        return true
    }

    /// Moves a folder (with everything in it) into `parent` (nil = the top level). False when either names no folder, or `parent` is the folder
    /// itself or inside it (a folder cannot go into its own subfolder).
    @discardableResult
    mutating func moveFolder(id: String, to parent: String?) -> Bool {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return false }
        if let parent {
            guard folder(id: parent) != nil, !isInside(parent, of: id) else { return false }
        }
        folders[i].parent = parent
        return true
    }

    /// Takes a folder away. What is in it (its subfolders, its apps and its profiles) moves up into the folder's parent; no profile is deleted. False when
    /// there is no such folder.
    @discardableResult
    mutating func deleteFolder(id: String) -> Bool {
        guard let gone = folder(id: id) else { return false }
        for i in folders.indices where folders[i].parent == id { folders[i].parent = gone.parent }
        for i in profiles.indices where profiles[i].folder == id { profiles[i].folder = gone.parent }
        for i in apps.indices where apps[i].folder == id { apps[i].folder = gone.parent }
        folders.removeAll { $0.id == id }
        return true
    }

    /// Puts the entry of the app with `key` (`ProfileApp.key`) in `folder` (nil = the top level). False when there is no such app or folder.
    @discardableResult
    mutating func moveApp(key: String, to folder: String?) -> Bool {
        guard let i = apps.firstIndex(where: { $0.key == key }) else { return false }
        if let folder, self.folder(id: folder) == nil { return false }
        apps[i].folder = folder
        return true
    }

    /// Puts a profile in `folder` (nil = the top level). False when there is no such profile or folder.
    @discardableResult
    mutating func moveProfile(id: String, to folder: String?) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        if let folder, self.folder(id: folder) == nil { return false }
        profiles[i].folder = folder
        return true
    }

    /// Keeps the file consistent: no duplicate ids, lists that name only existing profiles, no app with an empty list, and a
    /// non-empty `otherApps` (the first profile when it names none).
    private mutating func normalise() {
        var seen = Set<String>()
        profiles = profiles.filter { seen.insert($0.id).inserted }
        let ids = Set(profiles.map(\.id))
        apps = apps.compactMap { app in
            var a = app
            a.profiles = a.profiles.filter { ids.contains($0) }
            return a.profiles.isEmpty ? nil : a
        }
        otherApps = otherApps.filter { ids.contains($0) }
        if otherApps.isEmpty, let first = profiles.first { otherApps = [first.id] }
        normaliseFolders()
    }

    /// Folders: no duplicate or empty ids, a parent that names no folder reads as the top level, a folder that is its own ancestor (a loop in a
    /// file written by hand) goes to the top level, and a profile in a folder that is not there is at the top level.
    private mutating func normaliseFolders() {
        var seen = Set<String>()
        folders = folders.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        let known = Set(folders.map(\.id))
        for i in folders.indices {
            if let p = folders[i].parent, p == folders[i].id || !known.contains(p) { folders[i].parent = nil }
        }
        for i in folders.indices {                              // a loop: walk up; more steps than folders means one
            var steps = 0
            var at = folders[i].parent
            while let id = at, steps <= folders.count {
                at = folders.first { $0.id == id }?.parent
                steps += 1
            }
            if at != nil { folders[i].parent = nil }
        }
        for i in profiles.indices {
            if let f = profiles[i].folder, !known.contains(f) { profiles[i].folder = nil }
        }
        for i in apps.indices {
            if let f = apps[i].folder, !known.contains(f) { apps[i].folder = nil }
        }
    }

    private enum CodingKeys: String, CodingKey { case schema, profiles, apps, otherApps, folders }

    /// A file with no profile, or from a schema this build does not know, cannot be read: the engine keeps the last good one and the
    /// app does not write over it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? Self.schema
        guard schema == Self.schema else {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: c, debugDescription: "unknown profiles schema \(schema)")
        }
        var found: [Profile] = []
        var list = try c.nestedUnkeyedContainer(forKey: .profiles)
        while !list.isAtEnd {
            if let p = try? list.decode(Profile.self) { found.append(p) } else { _ = try? list.decode(DiscardedValue.self) }
        }
        guard !found.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .profiles, in: c, debugDescription: "the profiles file has no profile")
        }
        var folders: [ProfileFolder] = []
        if var list = try? c.nestedUnkeyedContainer(forKey: .folders) {
            while !list.isAtEnd {
                if let f = try? list.decode(ProfileFolder.self) { folders.append(f) } else { _ = try? list.decode(DiscardedValue.self) }
            }
        }
        self.init(profiles: found, apps: (try? c.decodeIfPresent([ProfileApp].self, forKey: .apps)) ?? [],
                  otherApps: (try? c.decodeIfPresent([String].self, forKey: .otherApps)) ?? [], folders: folders)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.schema, forKey: .schema)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(apps, forKey: .apps)
        try c.encode(otherApps, forKey: .otherApps)
        if !folders.isEmpty { try c.encode(folders, forKey: .folders) }          // left out when there are none: an older file keeps its bytes
    }

    /// Steps over one array element that could not be read, so the rest of the list still is.
    private struct DiscardedValue: Decodable { init(from decoder: Decoder) throws {} }
}

/// The engine's own memory, `state/profiles-state.json`: which profile is active, and the one last used in each app. A switch writes
/// this file and never the profiles file, so it races no edit and pushes out no backup.
struct ProfilesState: Equatable, Sendable, Codable {
    static let fileName = DeviceFiles.envision.profilesState

    var schema = 1
    /// The active profile's id; nil until the engine has chosen one.
    var active: String?
    /// App key (`ProfileApp.key`: its bundle id, else its path) -> the profile last used there. Only apps with a list of their own are kept here.
    var lastUsed: [String: String] = [:]
    /// The profile last used in the apps with no list of their own, all of them together (the owner, 2026-12-02: "It suppsoe to remember last state
    /// if app is not assigned"). nil until one was used there.
    var lastOther: String?

    init(active: String? = nil, lastUsed: [String: String] = [:], lastOther: String? = nil) {
        self.active = active
        self.lastUsed = lastUsed
        self.lastOther = lastOther
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        active = try c.decodeIfPresent(String.self, forKey: .active)
        lastUsed = try c.decodeIfPresent([String: String].self, forKey: .lastUsed) ?? [:]
        lastOther = try c.decodeIfPresent(String.self, forKey: .lastOther)
        // A file from before `lastOther`: when no app with a list of its own was ever used, the active profile is the one last used in the others.
        if lastOther == nil, lastUsed.isEmpty { lastOther = active }
    }
}

/// Reads and writes the state file. With no URL it keeps the state in memory (a test, and an engine without a data folder).
final class ProfilesStateStore: @unchecked Sendable {
    /// The Envision's file (`GDHUB_SUPPORT_DIR`, a throw-away folder under the unit tests).
    static var standard: ProfilesStateStore { ProfilesStateStore(url: DeviceFiles.envision.profilesStateURL) }

    /// The state file of the controller `files` names: its own active profile and last-used profiles (each controller has its own).
    static func forDevice(_ files: DeviceFiles) -> ProfilesStateStore { ProfilesStateStore(url: files.profilesStateURL) }

    private let url: URL?
    private let lock = NSLock()
    private var memory = ProfilesState()

    init(url: URL? = nil) { self.url = url }

    /// An empty state when there is no file or it cannot be read.
    func load() -> ProfilesState {
        lock.lock(); defer { lock.unlock() }
        guard let url else { return memory }
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(ProfilesState.self, from: data), s.schema == 1 else {
            return ProfilesState()
        }
        return s
    }

    func save(_ state: ProfilesState) {
        lock.lock(); defer { lock.unlock() }
        memory = state
        guard let url else { return }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? e.encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
