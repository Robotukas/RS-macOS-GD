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

/// What a controller can do, as data (docs/plans/omega-plan.md §1, "capabilities"): features read these and never a device id. Only the
/// ones the code needs so far are here; a missing one is off.
struct DeviceCapabilities: Codable, Equatable, Sendable {
    /// The device has a vendor control channel (the Envision's interface 4, the Bragi requests): only then may anything be sent to it, and
    /// only then are a control, a link, a controller host and an interface-4 reader built for it (`ControlChannelSenders`).
    var controlChannel: Bool?
    /// How many Button Shifters (docs/plans/omega-plan.md, O7e) a profile of this controller may have: any button can be Button Shifter 1...n, and
    /// while it is held the other controls send their picks from layer n. Missing or 0: none (the Envision's, whose pages are unchanged). At most
    /// `ControlOutput.maxShifters`.
    var buttonShifters: Int?
    /// A profile of this controller may give any button the role TrackPad Shifter (docs/plans/omega-plan.md, O7f): while it is held the touchpad's touch is the
    /// button's own zones. Needs a touchpad the engine reads (`listen`'s touch layout). Missing or false: none (the Envision's, whose pages are unchanged).
    var trackpadShifters: Bool?
}

/// What the Developer input monitor reads of a device besides its HID interfaces, as data (`listen` in a description file): the USB
/// interfaces it may open and read by their interrupt IN endpoint (by class triple, as a listening template's `match.usbInterfaces`),
/// and the words that say what each identity's role is ("PC position").
struct DeviceListen: Codable, Equatable, Sendable {
    var usbInterfaces: [DevUSBInterfaceMatch]?
    var roleWords: [String: String]?
}

/// What the engine reads of a device so that it can drive GDHub's game pad (docs/plans/omega-plan.md V3.2, V3.3), as data: the identity's role
/// whose receiver is read, the USB interface that carries the game pad (class triple and the IN endpoint's packet size, the layout guard)
/// and the HID keyboard interface whose key list carries the G-keys (page and usage pair, the report id of the key list, and the SHA-256
/// of that interface's report descriptor). Nothing about a device is named in the engine's code: it reads this.
struct DeviceEngineRead: Codable, Equatable, Sendable {
    /// The role of the identity that is read ("pcMode").
    var role: String
    /// The class triple of the game pad's USB interface.
    var xinputInterface: DevUSBInterfaceMatch
    /// The size of that interface's IN endpoint packets; another size means the layout is not the one decoded.
    var xinputPacketBytes: Int
    /// The number of that interface on the device (5 for the Omega's receiver), what a listening row names when it asks the engine to let go
    /// of it (`EngineCommand.releaseInterface`); nil: the row names none and the engine lets go of the one it reads.
    var xinputInterfaceNumber: Int?
    var keyList: KeyList

    struct KeyList: Codable, Equatable, Sendable {
        var usagePage: Int
        var usage: Int
        /// The input report that holds the key list.
        var reportID: Int
        /// Lowercase hex SHA-256 of the keyboard interface's report descriptor: the key list is decoded only when it matches.
        var descriptorSHA256: String
        /// The touchpad the same interface reports (docs/plans/omega-plan.md, O7c), under the same pinned descriptor: where its bytes are, its
        /// ranges, its click and the halves of the pad. nil: no touchpad is read. A descriptor that is not the pinned one decodes no touch either.
        var touch: TouchLayout? = nil
    }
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
    /// What the engine reads of the device to drive GDHub's pad with it; nil for a device the engine does not read (the Envision's own
    /// reader is compiled in).
    var engineRead: DeviceEngineRead?
    /// The `PadIdentity` id of the game pad this controller drives (docs/plans/ps-pad-identity-plan.md, PS5a): data, never a device test in
    /// Swift. nil: the controller uses what the engine uses without one (the saved `vhid.pad.identity`, else `PadIdentity.default`); an id
    /// this build does not know falls back the same way, so an older or newer file never breaks the pad.
    var padIdentity: String?
    /// Control ids this controller has beyond the Envision's lists (an Omega-only output such as the touchpad), so its profiles keep an output
    /// for them (`ControlSet`, `Profile.normalised`). nil or empty: the controller's controls are the Envision's, by role (§6).
    var extraControls: [String]?
    /// Controls that send their own function until a profile maps them, as the Envision's G2-G4 do (a built-in volume key): for the Omega the G-keys,
    /// whose own function is the key of the owner's SCUF-app setting (G1 types 1). A pick of any kind, "Nothing" included, is stored for them
    /// (it means the control is mapped); "As the controller sends it" removes the entry. nil or empty: the controller's own functions are the
    /// Envision's (`ControlMapping.builtInIDs`).
    var ownFunctionControls: [String]?
    /// Controls that can be given a keyboard key of their own in the controller's own app, in groups (docs/plans/omega-plan.md, O7b; the owner,
    /// 2026-12-08): GDHub learns the key (page 7) each group sends ("Learn its key…") and keeps it in the controller's own file
    /// (`DeviceFiles.learnedKeys`). The controls of one group share one key (the PC position cannot tell them apart: the touchpad's two halves) and
    /// so one frame button. A control with a learned key is treated as an own-function control (a G-key). The order is the order the frame
    /// buttons are given out in (`LearnedKeyPlan`), so it never changes what an existing key means. nil or empty: nothing can be learned.
    var learnableControls: [[String]]?
    /// What the controller's own app is called in words on its page ("SCUF's app"): where a button that GDHub cannot map on its own can be given a
    /// key of its own. nil: "the controller's own app".
    var vendorApp: String?
    /// What the controls that can learn a key are called in a line of words ("a paddle or side button"): the hint of Re-learn a control… says "Click
    /// <this> to learn its key again". nil: "a control that has a key to learn".
    var learnableWords: String?
    /// nil: no capability (nothing is sent to the device). The Envision's is compiled in.
    var capabilities: DeviceCapabilities?

    init(id: String, displayName: String, identities: [DeviceIdentity], listen: DeviceListen? = nil, signals: [DeviceSignalGroup]? = nil,
         engineRead: DeviceEngineRead? = nil, padIdentity: String? = nil, extraControls: [String]? = nil, capabilities: DeviceCapabilities? = nil,
         ownFunctionControls: [String]? = nil, vendorApp: String? = nil, learnableControls: [[String]]? = nil, learnableWords: String? = nil) {
        self.id = id; self.displayName = displayName; self.identities = identities; self.listen = listen; self.signals = signals
        self.engineRead = engineRead; self.padIdentity = padIdentity; self.extraControls = extraControls; self.capabilities = capabilities
        self.ownFunctionControls = ownFunctionControls
        self.vendorApp = vendorApp
        self.learnableControls = learnableControls
        self.learnableWords = learnableWords
    }

    /// The groups of controls that can learn a key (empty: none).
    var learnableGroups: [[String]] { learnableControls ?? [] }

    /// The G-key (1...5) a learnable control is, or nil: an own-function control that is a group on its own (O7n; the owner, 2026-12-10: "G1-G5 to
    /// F19-F23 in hardware"). Its learned key replaces the description's default source of that G-key (`GKeySources.derive(from:learned:)`) and the
    /// G-key keeps its own place in the canonical frame, so it takes no button after the learnable groups'.
    func learnableGKey(of control: String) -> Int? {
        guard (ownFunctionControls ?? []).contains(control), learnableGroups.contains([control]) else { return nil }
        return GKeySources.gKey(ofControl: control)
    }

    /// The learnable groups that are given a frame button after `LearnedKeyPlan.firstButton`, in the order of the list: every group but a G-key's.
    var frameGroups: [[String]] { learnableGroups.filter { group in !(group.count == 1 && learnableGKey(of: group[0]) != nil) } }

    /// The learnable G-keys: G-key number -> its control id.
    var learnableGKeyControls: [Int: String] {
        var out: [Int: String] = [:]
        for group in learnableGroups where group.count == 1 { if let g = learnableGKey(of: group[0]) { out[g] = group[0] } }
        return out
    }

    /// The group `control` is in, or nil.
    func learnableGroup(of control: String) -> [String]? { learnableGroups.first { $0.contains(control) } }

    /// Every control that sends a key of its own once it has one: the own-function controls and every learnable control. A pick of any kind
    /// (Nothing included) is stored for them, and "As the controller sends it" removes the entry.
    var keyControls: Set<String> { Set(ownFunctionControls ?? []).union(learnableGroups.flatMap { $0 }) }

    /// The learnable controls that are not in the Envision's lists (`ControlMapping.remappableIDs`): the mapping has to be told they exist
    /// (`ControlMapping.extraControlIDs`).
    var learnableExtraControls: [String] { learnableGroups.flatMap { $0 }.filter { !ControlMapping.remappableIDs.contains($0) } }

    // MARK: The touchpad (O7c)

    /// The touchpad the engine reads from the receiver's keyboard interface, or nil.
    var touchLayout: TouchLayout? { engineRead?.keyList.touch }

    /// The half of the touchpad `control` is, or nil.
    func touchHalf(of control: String) -> TouchLayout.Half? { touchLayout?.click.halves.first { $0.control == control } }

    /// The control of the drawing that opens the Touch menu (what the touch does, O7d), or nil.
    var touchMenuControl: String? { touchLayout?.menuControl }

    /// The controls of the touchpad's halves, left to right (empty without a touchpad).
    var touchControls: [String] { touchLayout?.halfControls ?? [] }

    /// The frame button of each touchpad half: the buttons after the learnable groups' with a button of their own (`LearnedKeyPlan.firstButton` + `frameGroups.count`), so a
    /// key learned later never moves a half and a half never moves a key. Empty without a touchpad.
    var touchButtons: [String: Int] {
        var out: [String: Int] = [:]
        for (i, c) in touchControls.enumerated() { out[c] = LearnedKeyPlan.firstButton + frameGroups.count + i }
        return out
    }

    /// What each touchpad half sends until a profile maps it: the pad's touchpad click (`TouchLayout.Click.output`). The mapping's own defaults.
    var ownDefaultOutputs: [String: ControlOutput] {
        guard let click = touchLayout?.click, let output = PadOutput(rawValue: click.output) else { return [:] }
        return Dictionary(uniqueKeysWithValues: click.halves.map { ($0.control, ControlOutput.pad(output)) })
    }

    /// The frame buttons of this controller's controls of their own: the learned keys' (`plan`) and the touchpad's halves.
    func ownButtons(plan: LearnedKeyPlan) -> [String: Int] { plan.ownButtons.merging(touchButtons) { a, _ in a } }

    /// Control ids beyond the Envision's lists that this controller's profiles may map: the learnable controls and the touchpad's halves.
    var ownExtraControls: [String] {
        var out = learnableExtraControls
        for c in touchControls where !ControlMapping.remappableIDs.contains(c) && !out.contains(c) { out.append(c) }
        return out
    }

    /// The device has a vendor control channel (see `DeviceCapabilities`).
    var hasControlChannel: Bool { capabilities?.controlChannel ?? false }

    /// How many Button Shifters a profile of this controller can have (0: the layers are not offered; the code is generic, the description enables it).
    var buttonShifters: Int { max(0, min(ControlOutput.maxShifters, capabilities?.buttonShifters ?? 0)) }

    /// A profile of this controller may have TrackPad Shifters (the code is generic, the description enables it).
    var hasTrackpadShifters: Bool { (capabilities?.trackpadShifters ?? false) && touchLayout != nil }

    /// GDHub can set this controller's light: only through its vendor control channel (the Omega's needs the vendor channel, O10, which does not
    /// exist yet). The profile chip's Colour ▸ is shown only where this is true (hidden, not greyed).
    var canSetLight: Bool { hasControlChannel }

    /// Its page has a Mapping mode: the engine reads the controller to drive GDHub's pad (`engineRead`), so what a button sends is GDHub's to
    /// decide, and the page has its drawing.
    var allowsMapping: Bool { engineRead != nil }

    /// The identity `padIdentity` names, or nil (none named, or an id this build does not know).
    var declaredPadIdentity: PadIdentity? { padIdentity.flatMap(PadIdentity.named) }

    /// The signal rows of an identity's role (every group that names it, later groups over earlier ones); empty when there are none.
    func signalRows(forRole role: String) -> [String: DeviceSignalRow] {
        var out: [String: DeviceSignalRow] = [:]
        for g in signals ?? [] where g.roles.contains(role) { out.merge(g.rows) { _, new in new } }
        return out
    }

    /// Why this description cannot be used on its own, or nil.
    var problem: String? {
        if id.trimmingCharacters(in: .whitespaces).isEmpty { return "the id is empty" }
        if !DeviceFiles.isPlainID(id) { return "the id is not a plain name (letters, digits, - and _): it names the device's folder" }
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
        if let e = engineRead, !roles.contains(e.role) { return "engineRead names a role no identity has" }
        if !learnableGroups.isEmpty {
            let all = learnableGroups.flatMap { $0 }
            if learnableGroups.contains(where: \.isEmpty) { return "a learnable group is empty" }
            if all.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return "a learnable control has no id" }
            if Set(all).count != all.count { return "a control is in two learnable groups" }
            // An own-function control may be learnable only as a G-key on its own (O7n): its group is itself and it is a G-key of the description.
            if learnableGroups.contains(where: { group in group.contains { (ownFunctionControls ?? []).contains($0) } && !(group.count == 1 && learnableGKey(of: group[0]) != nil) }) {
                return "a learnable control is also an own-function control"
            }
            if frameGroups.count > LearnedKeyPlan.maxGroups { return "too many learnable groups" }
        }
        if let touch = touchLayout {
            if let why = touch.problem { return why }
            if frameGroups.count + touch.click.halves.count > LearnedKeyPlan.maxGroups { return "too many controls with a frame button of their own" }
            let own = Set(touch.halfControls)
            if learnableGroups.flatMap({ $0 }).contains(where: own.contains) || (ownFunctionControls ?? []).contains(where: own.contains) {
                return "a touchpad half is also a learnable or own-function control"
            }
        }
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
                     DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a09, role: "idle")],
        capabilities: DeviceCapabilities(controlChannel: true))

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
