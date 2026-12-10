import Foundation

// The data model of Developer mode (docs/plans/developer-mode-plan.md, "Model"): templates (what a run asks the
// owner to do) and run reports (what the virtual pad sent for it). Both files are read back by other builds and by the
// compare tool, so decoding is tolerant: a missing key takes its default, an unknown key is ignored, and only the
// schema number decides whether a file is understood at all.

extension KeyedDecodingContainer {
    /// `decodeIfPresent` with a default. A key of the wrong type still throws: that is a broken file, not an old one.
    func value<T: Decodable>(_ key: Key, _ fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

/// A file written by a newer build (higher schema number) is refused rather than half-read.
struct DevSchemaError: Error, CustomStringConvertible, Equatable {
    let found: Int
    let supported: Int
    var description: String { "schema \(found) is newer than this build understands (\(supported))" }
}

// MARK: - Template

enum DevKind: String, Codable, CaseIterable {
    case rest, stick, trigger, digital, held
    /// No verdict: the step only records what the receiver sends while the owner works through it ("recorded"). It
    /// needs `recordReceiver` frames, so it always stores them. See `DevRecorder`.
    case record
    /// A question for the owner (no controls, no capture window): one button per answer in the bar. `consent: true` makes it
    /// the consent ask, the one that lets a run change the controller. Verdict `recorded`. See `DevChoices`.
    case ask
    /// "Switch the controller off, then on": ends when the run has seen the controller go inactive and then active again.
    case power
    /// A listening template's recording step (docs/plans/omega-plan.md §8): it takes no controls, listens to the template's `match`
    /// list for `seconds`, and judges nothing ("recorded"). Only a listening template may have one. See `DevListening`.
    case listen

    /// Whether a control of this layout kind fits a step of this kind; `rest` takes no control. A held step watches
    /// one pad item: a button, or a trigger held down.
    func fits(_ control: ControlLayout.Kind) -> Bool {
        switch self {
        case .ask, .power, .listen: return false
        case .rest: return true
        case .stick: return control == .stick
        case .trigger: return control == .trigger
        case .digital: return control == .button
        case .held: return control == .button || control == .trigger
        case .record: return control == .button || control == .trigger
        }
    }

    /// What a control must be for this kind, for the validation message.
    var fitsDescription: String {
        switch self {
        case .rest: return "no control"
        case .stick: return "a stick"
        case .trigger: return "a trigger"
        case .digital: return "a button"
        case .held: return "a button or a trigger"
        case .record: return "a button or a trigger"
        case .ask, .power, .listen: return "no control"
        }
    }

    /// Steps that never take a control, a capture window or the ready gate.
    var isDialogue: Bool { self == .ask || self == .power }

    var defaultSeconds: Double {
        switch self {
        case .rest: return 3
        case .stick: return 5
        case .trigger: return 3
        case .digital: return 3
        case .held: return 5
        case .record: return 20
        case .ask: return DevTemplate.askMaxSeconds
        case .power: return 120
        case .listen: return 10
        }
    }

    var defaultReleaseSeconds: Double { self == .stick || self == .trigger || self == .held ? 0.5 : 0 }
}

/// Per-step overrides of the judge's thresholds and of the simulated expectation. Flat on purpose: only the keys of the
/// step's kind mean anything, the rest are ignored, and a template written for a newer build with more keys still loads.
struct DevExpect: Codable, Equatable {
    // stick
    var minReports: Int?
    var extent: Double?
    var deadZone: Double?
    var otherStickStill: Bool?
    var requireReturn: Bool?
    /// Flick steps: instead of the four-direction circle the stick has to leave the dead zone from rest this many times
    /// (and come back). nil = the circle rule.
    var flicks: Int?
    /// false drops the four-direction check (flick steps); nil = true.
    var requireDirections: Bool?
    // trigger
    var peak: Double?
    var release: Double?
    // digital: replaces the simulated expectation; `times` is also the number of full pulls (peak, then release) a
    // trigger step needs (1 when nil)
    var items: DevExpectedItems?
    var times: Int?
    // held: the pad item that has to stay held ("RT", "A", a hat direction "N"…"NW"; nil = derived from the control)
    // and the trigger level that counts as held (0.5)
    var item: String?
    var minLevel: Double?
    var seconds: Double?
    /// Held steps only: controls (ids from the step's `controls`) that must be seen pressed and then let go while the
    /// held item stays held, so a step cannot pass without that hand-over ("hold G1, add Y, let go of G1, Y stays").
    var releases: [String]?
    /// Digital steps only: what the Mac's volume must do while the key is pressed, "unchanged" or "changes" (kept as
    /// text so a word from a newer build still loads; `DevTemplate.validate` rejects what this build does not know).
    /// Judged from CoreAudio change events and the receiver's 0x11 reports, see `DevVolume.swift`.
    var volume: String?
    /// Record steps only: how many presses in all (the sum over the step's controls of how often each came down) the
    /// owner is asked for. The step may end early once it is reached, every control has gone down and up, and the
    /// receiver has been quiet; nil = no count condition.
    var rises: Int?
    /// Record steps only: the step may end with no press at all. When no press has reached the app (not as a receiver report and
    /// not as a software event) this many seconds after Go, the step ends by itself, recorded as "No press reached the app in N s"
    /// (a result, not a failure or a skip), and the run goes on. Range 1...`DevTemplate.maxSeconds`; absent = the step waits for
    /// the press for as long as the owner takes (Skip is there). Used where a press may legitimately show nowhere.
    var noPressSeconds: Double?
    /// Listen steps only: a hands-still step. Every bit that changes while it runs is added to the run's noise mask (one per interface
    /// and report id), and the steps after it treat those bits as noise: a press is looked for everywhere else. Left out of the file
    /// when nil.
    var learnNoise: Bool?
    /// Digital steps on one untouched paddle or SAX key: exactly one pad item (a button, a D-pad direction or a trigger
    /// pull) comes with each press, whichever the controller's profile gives; the result names it. A step on one of those
    /// six keys that is left on Controller's profile takes this rule without saying so (`DevExpectation.resolve`).
    var builtInEcho: Bool?
    /// Control ids from the step's `controls` that are pressed first and let go last while the other controls are
    /// pressed (hold A, press SAX left). What each sends to the pad is worked out from the mapping; it has to stay
    /// held and is left out of "unexpected change". See `DevJudge`.
    var background: [String]?
    /// Digital steps only: the step is "press the profile button until the controller's light is the colour it had when the
    /// run began". The step ends when, after at least one press, the profile slot read back equals the run's start slot; it
    /// passes when the pad stayed quiet and the slot is back. The title and detail may carry `{profileStart}` and
    /// `{profileCycle}`, which the run core fills from the lights description's slot names (see `DevProfileText`). Without a
    /// start slot (nothing was read) the step is "press twice, pad quiet".
    var profileBack: Bool?
    /// Ask steps only: the answers, a list of words or the word `"lights"` (the lights description's `onDevice` light names,
    /// then "Nothing lit", "More than one", "Somewhere else"). See `DevChoices`.
    var choices: DevChoices?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minReports = try c.decodeIfPresent(Int.self, forKey: .minReports)
        extent = try c.decodeIfPresent(Double.self, forKey: .extent)
        deadZone = try c.decodeIfPresent(Double.self, forKey: .deadZone)
        otherStickStill = try c.decodeIfPresent(Bool.self, forKey: .otherStickStill)
        requireReturn = try c.decodeIfPresent(Bool.self, forKey: .requireReturn)
        flicks = try c.decodeIfPresent(Int.self, forKey: .flicks)
        requireDirections = try c.decodeIfPresent(Bool.self, forKey: .requireDirections)
        peak = try c.decodeIfPresent(Double.self, forKey: .peak)
        release = try c.decodeIfPresent(Double.self, forKey: .release)
        items = try c.decodeIfPresent(DevExpectedItems.self, forKey: .items)
        times = try c.decodeIfPresent(Int.self, forKey: .times)
        item = try c.decodeIfPresent(String.self, forKey: .item)
        minLevel = try c.decodeIfPresent(Double.self, forKey: .minLevel)
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds)
        releases = try c.decodeIfPresent([String].self, forKey: .releases)
        volume = try c.decodeIfPresent(String.self, forKey: .volume)
        rises = try c.decodeIfPresent(Int.self, forKey: .rises)
        noPressSeconds = try c.decodeIfPresent(Double.self, forKey: .noPressSeconds)
        learnNoise = try c.decodeIfPresent(Bool.self, forKey: .learnNoise)
        builtInEcho = try c.decodeIfPresent(Bool.self, forKey: .builtInEcho)
        background = try c.decodeIfPresent([String].self, forKey: .background)
        profileBack = try c.decodeIfPresent(Bool.self, forKey: .profileBack)
        choices = try c.decodeIfPresent(DevChoices.self, forKey: .choices)
    }

    /// `volume` as a value; nil when absent or not a word this build knows.
    var volumeExpectation: DevVolumeExpectation? { volume.flatMap(DevVolumeExpectation.init(rawValue:)) }
}

/// What a digital control should do on the pad: the buttons that go down, the hat direction (N, NE … NW) and Guide.
/// Empty means "nothing on the pad": the control is not forwarded (G keys, Profile) and the pad must stay quiet.
struct DevExpectedItems: Codable, Equatable {
    var buttons: [String] = []
    var hat: String?
    var guide = false
    /// The pad's triggers the step pulls all the way (one full pull per press), the other one staying still. Left out of
    /// the file when false, so every older template and report keeps its bytes.
    var lt = false
    var rt = false
    /// The step presses LT or RT and the mapping sends that trigger to Nothing: the pad must stay still, which is not
    /// the same as "nothing was worked out" (that one judges the control's own trigger). Worked out from the mapping at
    /// run time, so it is not part of the file.
    var mappedToNothing = false

    init(buttons: [String] = [], hat: String? = nil, guide: Bool = false, lt: Bool = false, rt: Bool = false) {
        self.buttons = buttons
        self.hat = hat
        self.guide = guide
        self.lt = lt
        self.rt = rt
    }

    private enum CodingKeys: String, CodingKey { case buttons, hat, guide, lt, rt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        buttons = try c.value(.buttons, [])
        hat = try c.decodeIfPresent(String.self, forKey: .hat)
        guide = try c.value(.guide, false)
        lt = try c.value(.lt, false)
        rt = try c.value(.rt, false)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(buttons, forKey: .buttons)
        try c.encodeIfPresent(hat, forKey: .hat)
        try c.encode(guide, forKey: .guide)
        if lt { try c.encode(true, forKey: .lt) }
        if rt { try c.encode(true, forKey: .rt) }
    }

    init(items: Set<PadItem>, lt: Bool = false, rt: Bool = false) {
        buttons = PadItem.buttonItems.filter { items.contains($0) }.map(\.name)
        hat = PadHat.value(for: items).flatMap { $0 == 0 ? nil : PadHat.name($0) }
        guide = items.contains(.guide)
        self.lt = lt
        self.rt = rt
    }

    var isEmpty: Bool { buttons.isEmpty && hat == nil && !guide && !lt && !rt }

    /// The triggers as pad triggers.
    var triggers: [PadTrigger] { (lt ? [PadTrigger.left] : []) + (rt ? [.right] : []) }

    /// The same expectation as pad items, which is what the judge compares with. Names that mean nothing are skipped
    /// here and reported by `DevTemplate.validate`. The triggers are not items: see `triggers`.
    var items: Set<PadItem> {
        var s = Set(buttons.compactMap(PadItem.init(name:)))
        if let hat, let v = PadHat.value(named: hat) { s.formUnion(PadHat.items(v)) }
        if guide { s.insert(.guide) }
        return s
    }

    /// "A, D-pad left, Guide", or "nothing on the pad"; a pulled trigger adds "LT" and the other one "RT still".
    var summary: String { summary(times: nil) }

    /// The Expected cell of the result table: the same with the number of presses ("R3 ×10", "LT ×2 (full pull), RT still").
    func summary(times: Int?) -> String {
        if isEmpty { return "nothing on the pad" }
        let n = (times ?? 1) > 1 ? " ×\(times!)" : ""
        var parts = buttons.map { PadItem(name: $0)?.ownerName ?? $0 }
        if let hat {
            // The D-pad in words ("D-pad up"), not the hat's compass letter.
            if let v = PadHat.value(named: hat), v != 0 { parts += PadHat.items(v).sorted().map(\.name) } else { parts.append("hat \(hat)") }
        }
        if guide { parts.append("Guide") }
        var out: [String] = []
        if !parts.isEmpty { out.append(parts.joined(separator: ", ") + n) }
        for (pulled, name) in [(lt, "LT"), (rt, "RT")] where pulled { out.append(name + n + (n.isEmpty ? "" : " (full pull)")) }
        if lt != rt { out.append((lt ? "RT" : "LT") + " still") }
        return out.joined(separator: ", ")
    }
}

struct DevToggleInputPath: Codable, Equatable {
    var values: [String] = []
    var intervalMs = 1000
    var count = 1

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        values = try c.value(.values, [])
        intervalMs = try c.value(.intervalMs, 1000)
        count = try c.value(.count, 1)
    }
}

/// Something the app does during a held step: hands the controller over between input paths while the owner holds.
struct DevAction: Codable, Equatable {
    var toggleInputPath: DevToggleInputPath?
    init() {}
}

struct DevRequires: Codable, Equatable {
    /// control id → the output the control must currently send (`"g1": "y"`). The value comes from a closed
    /// vocabulary, exactly `ControlOutput(string:)`: a pad output id (`y`, `dpad_up`, `lt`, `guide` …), `nothing` or
    /// `built_in` (G2-G4 only). It is compared with `ControlMapping.effectiveOutput`, so a control left alone
    /// "sends" its default. A step whose requirement is not met is skipped, not failed.
    var mapping: [String: String]?
    init() {}
}

/// What a whole template needs before Start is worth pressing (a step's own needs are `DevRequires`). Left out of the file when nil.
struct DevTemplateRequires: Codable, Equatable {
    /// true = the engine's controller-hold ("Let GDHub run the controller") is on and holding: the picker refuses the template with a
    /// plain reason until it is (app-profiles plan, row 21). Read from the app's mirror of the engine status.
    var hold: Bool?
    /// true = the engine may post keyboard and mouse events (macOS's Accessibility permission, `keysAllowed` in the engine status): the picker
    /// refuses the template with a plain reason until it does (row 24). Left out of the file when nil.
    var keys: Bool?
    init(hold: Bool? = nil, keys: Bool? = nil) { self.hold = hold; self.keys = keys }
}

struct DevStep: Codable, Equatable {
    var id = ""
    /// Decoded as text and checked by `DevTemplate.validate`, so a template with a kind from a newer build is still
    /// listed, with a problem, instead of vanishing.
    var kind = ""
    var controls: [String] = []
    var title = ""
    var detail = ""
    var seconds: Double?
    var readySeconds: Double?
    var releaseSeconds: Double?
    var expect: DevExpect?
    var requires: DevRequires?
    var actions: [DevAction]?
    /// Ask steps only: this is the consent ask (its answers are always "Go on" and "Stop"). Only "Go on" lets the run change
    /// the controller. Left out of the file when nil.
    var consent: Bool?
    /// Named operations on the controller's own channel, done in order at the step's start (before its ready phase). The bytes
    /// come from the device's hardware description, never from the template. Left out of the file when nil.
    var controller: [DevControllerOpSpec]?
    /// A listening step only: the ids of the controls (of the device's bundled layout) the step asks the owner to use, so the page's
    /// drawing can light them. It is for the eyes only: it changes nothing about what the step listens to or records. Left out of the
    /// file when nil, so every existing template keeps its bytes.
    var shows: [String]?

    init(id: String, kind: DevKind, controls: [String] = [], title: String, detail: String = "",
         seconds: Double? = nil, readySeconds: Double? = nil, releaseSeconds: Double? = nil) {
        self.id = id
        self.kind = kind.rawValue
        self.controls = controls
        self.title = title
        self.detail = detail
        self.seconds = seconds
        self.readySeconds = readySeconds
        self.releaseSeconds = releaseSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, "")
        kind = try c.value(.kind, "")
        controls = try c.value(.controls, [])
        title = try c.value(.title, "")
        detail = try c.value(.detail, "")
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds)
        readySeconds = try c.decodeIfPresent(Double.self, forKey: .readySeconds)
        releaseSeconds = try c.decodeIfPresent(Double.self, forKey: .releaseSeconds)
        expect = try c.decodeIfPresent(DevExpect.self, forKey: .expect)
        requires = try c.decodeIfPresent(DevRequires.self, forKey: .requires)
        actions = try c.decodeIfPresent([DevAction].self, forKey: .actions)
        consent = try c.decodeIfPresent(Bool.self, forKey: .consent)
        controller = try c.decodeIfPresent([DevControllerOpSpec].self, forKey: .controller)
        shows = try c.decodeIfPresent([String].self, forKey: .shows)
    }

    var devKind: DevKind? { DevKind(rawValue: kind) }

    /// The consent ask: only an ask step can be one.
    var isConsentAsk: Bool { devKind == .ask && consent == true }

    /// The step asks the controller's own channel for something (it has at least one op that is not an ask of the engine).
    var hasControllerOps: Bool { (controller ?? []).contains { !$0.isEngineOp } }

    /// The step asks the background engine for something that is not about the controller (the test profiles, the keys test).
    var hasEngineOps: Bool { (controller ?? []).contains { $0.isEngineOp && !$0.isKeysProbeOp } }

    /// The step asks the throwaway keys probe (K1) for something: arm, disarm, status, crash, terminate. The app does it itself, no engine needed.
    var hasKeysProbeOps: Bool { (controller ?? []).contains(where: \.isKeysProbeOp) }

    /// A timed ask's length in seconds (1...`DevTemplate.askMaxSeconds`); nil for every other step and for a question without a limit.
    var askSeconds: Double? {
        guard devKind == .ask, let s = seconds else { return nil }
        return min(max(s, 1), DevTemplate.askMaxSeconds)
    }

    /// The toggle actions in order. They run one after the other.
    var toggleActions: [DevToggleInputPath] { (actions ?? []).compactMap(\.toggleInputPath) }

    /// A step that switches the input path while it runs (needs the background engine).
    var hasInputPathActions: Bool { toggleActions.contains { !$0.values.isEmpty && $0.count >= 1 } }

    /// Every path write of the step as milliseconds from the window start, in order: each toggle cycles through its
    /// `values` `count` times, one write per `intervalMs`, starting at the window start; the next toggle starts when the
    /// previous one has completed (its last interval has run out).
    var inputPathSchedule: [(offsetMs: Int, value: String)] {
        var out: [(offsetMs: Int, value: String)] = []
        var base = 0
        for t in toggleActions where !t.values.isEmpty && t.count >= 1 {
            let step = max(t.intervalMs, 1)
            for k in 0..<t.count { out.append((base + k * step, t.values[k % t.values.count])) }
            base += t.count * step
        }
        return out
    }

    /// When the last action has completed, ms from the window start; nil without actions.
    var inputPathActionsMs: Int? {
        let toggles = toggleActions.filter { !$0.values.isEmpty && $0.count >= 1 }
        return toggles.isEmpty ? nil : toggles.reduce(0) { $0 + $1.count * max($1.intervalMs, 1) }
    }

    /// A held step with actions keeps its window until the last action is done and this much has passed.
    static let afterActionsSeconds = 1.5

    static let readyRange: ClosedRange<Double> = 0...30
    static let releaseRange: ClosedRange<Double> = 0...10
    static let defaultReadySeconds = 2.0

    /// Length of the capture window after clamping into 1…`DevTemplate.maxSeconds`.
    var effectiveSeconds: Double {
        min(max(seconds ?? devKind?.defaultSeconds ?? 3, 1), devKind == .ask ? DevTemplate.askMaxSeconds : DevTemplate.maxSeconds)
    }

    /// How long the window really runs: `effectiveSeconds`, except that a held step with actions ends
    /// `afterActionsSeconds` after its last action has completed.
    var windowSeconds: Double {
        if devKind == .held, let ms = inputPathActionsMs { return Double(ms) / 1000 + Self.afterActionsSeconds }
        return effectiveSeconds
    }

    /// Minimum "hands off" time before Go; the hands-still gate may extend it.
    var effectiveReadySeconds: Double {
        min(max(readySeconds ?? Self.defaultReadySeconds, Self.readyRange.lowerBound), Self.readyRange.upperBound)
    }

    /// The "let go" tail after the window.
    var effectiveReleaseSeconds: Double {
        min(max(releaseSeconds ?? devKind?.defaultReleaseSeconds ?? 0, Self.releaseRange.lowerBound), Self.releaseRange.upperBound)
    }
}

/// What a listening template listens to (`match` in the file): one vendor, the products of that vendor to read, and optionally
/// the HID usage pages to read of them. Ids are hex strings ("0x1b1c") or plain integers in the file and written as hex strings.
/// No id is in the code: a listening row for a third device is new data (docs/plans/omega-plan.md §8).
struct DevMatch: Codable, Equatable {
    var vendorId: Int
    var productIds: [Int]
    /// Left out of the file when nil (every interface of the listed products).
    var usagePages: [Int]?
    /// USB interfaces of the listed products that the run may open and read (their interrupt IN endpoint only), when no driver and no
    /// other program holds them: the ones the HID tap cannot see (a game pad's Xbox-protocol interface has no HID descriptor). Left out
    /// of the file when nil.
    var usbInterfaces: [DevUSBInterfaceMatch]?

    init(vendorId: Int, productIds: [Int], usagePages: [Int]? = nil, usbInterfaces: [DevUSBInterfaceMatch]? = nil) {
        self.vendorId = vendorId
        self.productIds = productIds
        self.usagePages = usagePages
        self.usbInterfaces = usbInterfaces
    }

    private enum CodingKeys: String, CodingKey { case vendorId, productIds, usagePages, usbInterfaces }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vendorId = try Self.number(c, .vendorId)
        productIds = try Self.numbers(c, .productIds) ?? []
        usagePages = try Self.numbers(c, .usagePages)
        usbInterfaces = try c.decodeIfPresent([DevUSBInterfaceMatch].self, forKey: .usbInterfaces)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.hex(vendorId), forKey: .vendorId)
        try c.encode(productIds.map(Self.hex), forKey: .productIds)
        try c.encodeIfPresent(usagePages?.map(Self.hex), forKey: .usagePages)
        try c.encodeIfPresent(usbInterfaces, forKey: .usbInterfaces)
    }

    /// "0x1b1c", four digits at least.
    static func hex(_ n: Int) -> String {
        let digits = String(n, radix: 16)
        return "0x" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    private static func number(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Int {
        if let n = try? c.decode(Int.self, forKey: key) { return n }
        let s = try c.decode(String.self, forKey: key)
        guard let n = DeviceIdentity.parseHex(s) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not a hex number: \(s)")
        }
        return n
    }

    /// A list whose items are hex strings or integers; nil when the key is absent.
    private static func numbers(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> [Int]? {
        guard c.contains(key) else { return nil }
        if let ints = try? c.decode([Int].self, forKey: key) { return ints }
        var list = try c.nestedUnkeyedContainer(forKey: key)
        var out: [Int] = []
        while !list.isAtEnd {
            if let n = try? list.decode(Int.self) { out.append(n); continue }
            let s = try list.decode(String.self)
            guard let n = DeviceIdentity.parseHex(s) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not a hex number: \(s)")
            }
            out.append(n)
        }
        return out
    }
}

/// One USB interface a listening template may open to read: its class, subclass and protocol, as the interface descriptor states them
/// (`usbInterfaces` in a `match`). In the file each number is an integer or a hex string ("0xff"); it is written as a hex string.
struct DevUSBInterfaceMatch: Codable, Equatable {
    var interfaceClass: Int
    var subClass: Int
    var interfaceProtocol: Int

    init(interfaceClass: Int, subClass: Int, interfaceProtocol: Int) {
        self.interfaceClass = interfaceClass; self.subClass = subClass; self.interfaceProtocol = interfaceProtocol
    }

    private enum CodingKeys: String, CodingKey {
        case interfaceClass = "class", subClass = "subclass", interfaceProtocol = "protocol"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        interfaceClass = try Self.number(c, .interfaceClass)
        subClass = try Self.number(c, .subClass)
        interfaceProtocol = try Self.number(c, .interfaceProtocol)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.hex(interfaceClass), forKey: .interfaceClass)
        try c.encode(Self.hex(subClass), forKey: .subClass)
        try c.encode(Self.hex(interfaceProtocol), forKey: .interfaceProtocol)
    }

    /// "0xff", two digits at least.
    static func hex(_ n: Int) -> String {
        let digits = String(n, radix: 16)
        return "0x" + String(repeating: "0", count: max(0, 2 - digits.count)) + digits
    }

    private static func number(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Int {
        if let n = try? c.decode(Int.self, forKey: key) { return n }
        let s = try c.decode(String.self, forKey: key)
        guard let n = DeviceIdentity.parseHex(s) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not a hex number: \(s)")
        }
        return n
    }

    func matches(_ i: DevUSBInterfaceClass) -> Bool {
        i.interfaceClass == interfaceClass && i.subClass == subClass && i.interfaceProtocol == interfaceProtocol
    }
}

struct DevTemplate: Codable, Equatable {
    /// The part of a template's notes the bar shows on its one line: what to set up and what to do afterwards (the picks,
    /// "Do not press Profile", "Afterwards: Mapping → Reset all remaps"). The long explanation that follows "Use it after …"
    /// stays in the popover that opens from the line. Notes without that marker are shown whole.
    static func notesHead(_ notes: String) -> String {
        let head = notes.range(of: " Use it after").map { String(notes[..<$0.lowerBound]) } ?? notes
        return head.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let schemaVersion = 1
    /// Longest window a template may ask for (the sleep test waits two minutes for the controller to doze off).
    static let maxSeconds = 120.0
    /// Longest an ask step may wait (a timed question such as "press when the lights stop being magenta"; the Omega's sleep question
    /// waits up to 12 minutes, 720 s, so the limit is 15 minutes).
    static let askMaxSeconds = 900.0
    static let knownPaths = ["engine", "shadow", "driver"]

    var schema = DevTemplate.schemaVersion
    var id = ""
    var version = 1
    var title = ""
    var notes = ""
    /// Input paths to run the template on, one pass each; nil = the user's chosen target.
    var paths: [String]?
    /// true = every step stores the receiver frames whose non-stick bytes changed (`DevAttempt.receiver`); nil = only
    /// `record` steps do. Left out of the file when nil, so existing templates keep their bytes.
    var recordReceiver: Bool?
    /// true = the run keeps the controller-hold (the engine's "Let GDHub run the controller"): it does not give the controller back
    /// first, and so it asks the controller for nothing (a template with controller ops is refused with this flag). For the checks that
    /// look at GDHub holding the controller (app-profiles plan, rows 21...24). Left out of the file when nil, so existing templates keep
    /// their bytes. Every other template that takes a controller lease makes the hold give the controller back first and waits for it;
    /// the hold sets up again when the run ends.
    var underHold: Bool?
    /// What the template needs before Start (`requires.hold`: the hold is on and holding). Left out of the file when nil.
    var requires: DevTemplateRequires?
    /// The controller the row is for: a `DeviceRegistry` id, or `DevTemplate.anyDevice` ("Every controller"). nil = the Envision
    /// Pro, and left out of the file, so the Envision's rows keep their bytes (and their SHA-256 pins).
    var device: String?
    /// For a listening row: what to listen to. nil = an ordinary row (a template with `match` is a "listening template"). Left out
    /// of the file when nil.
    var match: DevMatch?
    /// true = a listening run also watches, read only, the volume, mute and data source of the Mac's sound devices (the default output
    /// and input, and the ones named like the matched USB product) and records every change (`audioEvents`). Listening templates only.
    /// Left out of the file when nil, so every other template keeps its bytes.
    var watchAudio: Bool?
    /// A listening run records, at the start and at the end of every step, who holds each USB interface of the matched devices that has one of
    /// these class triples: the process names of the interface's user clients (no pid), read from the registry; nothing is opened. Listening
    /// templates only. Left out of the file when nil, so every other template keeps its bytes (`DevAttempt.usbHolders`).
    var watchUSBHolders: [DevUSBInterfaceMatch]?
    /// true = the run records, at the start and at the end of every step, what the registry says about GDHub's published pad (`DevPadRegistry`):
    /// its properties, the classes bound below it, every HID device with the PlayStation pad's IDs and whose it is, and the synthetic copies.
    /// Registry only. Left out of the file when nil, so every other template keeps its bytes (`DevAttempt.padRegistry`).
    var watchPad: Bool?
    /// true = a text box, with the keyboard focus, is shown in the instruction box for the whole run (the key silence's check: G1's key lands in it, so the
    /// owner can see what the Mac received). Listening templates only. Left out of the file when nil, so every other template keeps its bytes.
    var typingBox: Bool?
    var steps: [DevStep] = []

    init(id: String, version: Int = 1, title: String, notes: String = "", paths: [String]? = nil,
         recordReceiver: Bool? = nil, underHold: Bool? = nil, requires: DevTemplateRequires? = nil,
         device: String? = nil, match: DevMatch? = nil, watchAudio: Bool? = nil, watchUSBHolders: [DevUSBInterfaceMatch]? = nil,
         watchPad: Bool? = nil, typingBox: Bool? = nil, steps: [DevStep]) {
        self.watchPad = watchPad
        self.typingBox = typingBox
        self.id = id
        self.version = version
        self.title = title
        self.notes = notes
        self.paths = paths
        self.recordReceiver = recordReceiver
        self.underHold = underHold
        self.requires = requires
        self.device = device
        self.match = match
        self.watchAudio = watchAudio
        self.watchUSBHolders = watchUSBHolders
        self.steps = steps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.value(.schema, DevTemplate.schemaVersion)
        if schema > DevTemplate.schemaVersion { throw DevSchemaError(found: schema, supported: DevTemplate.schemaVersion) }
        id = try c.value(.id, "")
        version = try c.value(.version, 1)
        title = try c.value(.title, "")
        notes = try c.value(.notes, "")
        paths = try c.decodeIfPresent([String].self, forKey: .paths)
        recordReceiver = try c.decodeIfPresent(Bool.self, forKey: .recordReceiver)
        underHold = try c.decodeIfPresent(Bool.self, forKey: .underHold)
        requires = try? c.decodeIfPresent(DevTemplateRequires.self, forKey: .requires)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        match = try c.decodeIfPresent(DevMatch.self, forKey: .match)
        watchAudio = try c.decodeIfPresent(Bool.self, forKey: .watchAudio)
        watchUSBHolders = try c.decodeIfPresent([DevUSBInterfaceMatch].self, forKey: .watchUSBHolders)
        watchPad = try c.decodeIfPresent(Bool.self, forKey: .watchPad)
        typingBox = try c.decodeIfPresent(Bool.self, forKey: .typingBox)
        steps = try c.value(.steps, [])
    }

    /// `device` of a row that every controller shows.
    static let anyDevice = "any"
    /// The kinds of step a listening template may have: questions and the listening record step.
    static let listeningKinds: [DevKind] = [.ask, .listen]

    /// The controller the row belongs to (nil = the Envision Pro); `anyDevice` for "Every controller".
    var deviceID: String { device ?? DeviceRegistry.envisionID }
    var isForEveryController: Bool { device == Self.anyDevice }
    /// A template with a `match` block listens; it does not decode.
    var isListening: Bool { match != nil }

    /// True when any step asks the controller for something. Such a template runs under the takeover guard (a lease, the
    /// consent ask, one restore at the end); it has no re-run after the run and no `paths` (Back stays: the ops of the step it lands on are done again).
    var hasControllerOps: Bool { steps.contains { $0.hasControllerOps } }

    /// True when any step asks the engine for the test profiles or the keys test: the run needs the background engine and its link. It takes no
    /// lease and changes nothing on the controller.
    var hasEngineOps: Bool { steps.contains { $0.hasEngineOps } }

    /// True when any step asks the keys probe (K1) for something: a run that arms, disarms or crashes it cannot be run again step by step.
    var hasKeysProbeOps: Bool { steps.contains { $0.hasKeysProbeOps } }

    /// Whether the step at `index` stores receiver frames.
    func recordsReceiver(stepAt index: Int) -> Bool {
        recordReceiver == true || (steps.indices.contains(index) && steps[index].devKind == .record)
    }

    static func decode(_ data: Data) throws -> DevTemplate { try JSONDecoder().decode(DevTemplate.self, from: data) }

    /// Pretty, sorted keys: what the bundled files and the on-disk copies look like.
    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    // MARK: Validation

    struct Validation: Equatable {
        /// Start stays disabled while one of these stands.
        var errors: [String] = []
        /// The template runs, with the value clamped.
        var warnings: [String] = []
        var messages: [String] { errors + warnings }
    }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// Messages in the plan's style ("full.json step 7: unknown control g6"), errors first.
    func validate(layout: ControlLayout?, hardware: HardwareDescription = .bundled, lights: LightsDescription = .bundled) -> [String] {
        validation(layout: layout, hardware: hardware, lights: lights).messages
    }

    /// `hardware` and `lights` are the device's descriptions: the controller ops are checked against them (the key table, the
    /// number of LEDs), and so is the `"lights"` choice of an ask. A listening template names controls in words and is checked against
    /// no layout (`layout` is nil for it; a template that needs a layout and gets none says so).
    func validation(layout: ControlLayout?, hardware: HardwareDescription = .bundled, lights: LightsDescription = .bundled) -> Validation {
        var v = Validation()
        var controllerState = ControllerValidationState()
        let file = (id.isEmpty ? "template" : id) + ".json"
        if !Self.isValidID(id) {
            v.errors.append("\(file): id \"\(id)\" may only use lowercase letters, digits and dashes")
        }
        if version < 1 { v.errors.append("\(file): version must be 1 or more") }
        if steps.isEmpty { v.errors.append("\(file): has no steps") }
        validateDevice(file: file, into: &v)
        if let paths {
            if paths.isEmpty { v.errors.append("\(file): paths is empty (leave it out to run on the chosen target)") }
            for p in paths where !Self.knownPaths.contains(p) {
                v.errors.append("\(file): paths value \"\(p)\" is not engine, shadow or driver")
            }
        }
        var firstIndexOfID: [String: Int] = [:]
        for (i, step) in steps.enumerated() {
            let at = "\(file) step \(i + 1)"
            if step.id.isEmpty {
                v.errors.append("\(at): has no id")
            } else if let first = firstIndexOfID[step.id] {
                v.errors.append("\(at): duplicate step id \"\(step.id)\" (also step \(first + 1))")
            } else {
                firstIndexOfID[step.id] = i
            }
            let kind = step.devKind
            if kind == nil { v.errors.append("\(at): unknown kind \"\(step.kind)\"") }
            if kind == .rest {
                if !step.controls.isEmpty { v.errors.append("\(at): a rest step takes no controls") }
            } else if kind == .ask || kind == .power || kind == .listen {
                if !step.controls.isEmpty {
                    v.errors.append("\(at): \(kind == .ask ? "an ask" : kind == .listen ? "a listen" : "a power") step takes no controls")
                }
            } else if kind != nil, step.controls.isEmpty {
                v.errors.append("\(at): needs at least one control")
            }
            if isListening {
                // A listening row names controls in words: no control, no layout, nothing asked of the controller.
                if let kind, !Self.listeningKinds.contains(kind) {
                    v.errors.append("\(at): a listening template may only have \(Self.listeningKindNames) steps, not \(kind.rawValue)")
                }
                if !step.controls.isEmpty, kind != .ask {
                    v.errors.append("\(at): a listening template's steps take no controls (it names them in words)")
                }
                // The one exception is the key silence's check (docs/plans/omega-plan.md V3.5, P2): `keyMute` and `keyMuteEnd` switch a key off on the Mac
                // for the run and put it back; they ask the engine, never the controller.
                // The keys probe's ops (K1, deleted after K1) are the same kind of exception: the app asks the probe, never the controller.
                if step.hasControllerOps || (step.controller ?? []).contains(where: { $0.isEngineOp && !DevControllerOpSpec.keyMuteOps.contains($0.op) && !$0.isKeysProbeOp }) {
                    v.errors.append("\(at): a listening template asks the controller and the engine for nothing")
                }
            }
            validateShows(step, at: at, into: &v)
            for cid in step.controls {
                guard let layout else {
                    if !isListening { v.errors.append("\(at): no controller layout to check control \(cid) against") }
                    continue
                }
                guard let control = layout.control(id: cid) else {
                    v.errors.append("\(at): unknown control \(cid)")
                    continue
                }
                if let kind, kind != .rest, !kind.isDialogue, !kind.fits(control.kind) {
                    v.errors.append("\(at): a \(kind.rawValue) step does not fit control \(cid) (a \(control.kind.rawValue))")
                }
            }
            let secondsLimit = kind == .ask ? Self.askMaxSeconds : Self.maxSeconds
            if let s = step.seconds, !(1...secondsLimit).contains(s) {
                v.warnings.append("\(at): seconds \(Self.number(s)) is outside 1…\(Self.number(secondsLimit)), using \(Self.number(step.effectiveSeconds))")
            }
            if let s = step.readySeconds, !DevStep.readyRange.contains(s) {
                v.warnings.append("\(at): readySeconds \(Self.number(s)) is outside \(Self.number(DevStep.readyRange.lowerBound))…\(Self.number(DevStep.readyRange.upperBound)), using \(Self.number(step.effectiveReadySeconds))")
            }
            if let s = step.releaseSeconds, !DevStep.releaseRange.contains(s) {
                v.warnings.append("\(at): releaseSeconds \(Self.number(s)) is outside \(Self.number(DevStep.releaseRange.lowerBound))…\(Self.number(DevStep.releaseRange.upperBound)), using \(Self.number(step.effectiveReleaseSeconds))")
            }
            for (cid, value) in (step.requires?.mapping ?? [:]).sorted(by: { $0.key < $1.key }) {
                if layout?.control(id: cid) == nil {
                    v.errors.append("\(at): unknown control \(cid) in requires")
                    continue
                }
                guard let output = ControlOutput(string: value) else {
                    v.errors.append("\(at): requires names unknown output \"\(value)\" (use a pad output such as y or dpad_up, nothing, or built_in)")
                    continue
                }
                if !ControlMapping.remappableIDs.contains(cid) {
                    v.errors.append("\(at): requires names \(cid), which has no output that can be remapped")
                } else if output == .builtIn, !ControlMapping.builtInIDs.contains(cid) {
                    v.errors.append("\(at): requires built_in for \(cid), but built_in is valid only for g2, g3, g4 and the paddle and SAX keys")
                }
            }
            if let items = step.expect?.items {
                for name in items.buttons where !PadItem.buttonItems.contains(where: { $0.name == name }) {
                    v.errors.append("\(at): expect names unknown button \"\(name)\"")
                }
                if let hat = items.hat, PadHat.value(named: hat).map({ $0 == 0 }) ?? true {
                    v.errors.append("\(at): expect names unknown hat direction \"\(hat)\"")
                }
            }
            if let t = step.expect?.times, t < 1 {
                v.errors.append("\(at): expect times \(t) must be 1 or more")
            }
            if let f = step.expect?.flicks {
                if kind != nil, kind != .stick {
                    v.errors.append("\(at): expect flicks only applies to stick steps")
                } else if f < 1 {
                    v.errors.append("\(at): expect flicks \(f) must be 1 or more")
                }
            }
            if kind == .held {
                if let name = step.expect?.item, DevHeldItem(name: name) == nil {
                    v.errors.append("\(at): expect names unknown item \"\(name)\" (use RT, LT, a button such as A, or a hat direction N…NW)")
                }
                if let level = step.expect?.minLevel, !(level > 0 && level <= 1) {
                    v.errors.append("\(at): expect minLevel \(Self.number(level)) must be above 0 and at most 1")
                }
            }
            if let releases = step.expect?.releases {
                if kind != nil, kind != .held {
                    v.errors.append("\(at): expect releases only applies to held steps")
                } else {
                    for id in releases where !step.controls.contains(id) {
                        v.errors.append("\(at): expect releases names \(id), which is not one of the step's controls")
                    }
                }
            }
            if let rises = step.expect?.rises {
                if kind != nil, kind != .record {
                    v.errors.append("\(at): expect rises only applies to record steps")
                } else if rises < 1 {
                    v.errors.append("\(at): expect rises \(rises) must be 1 or more")
                }
            }
            if kind == .listen, !isListening {
                v.errors.append("\(at): a listen step belongs to a listening template (one with a match block)")
            }
            if step.expect?.learnNoise == true {
                if kind != nil, kind != .listen {
                    v.errors.append("\(at): expect learnNoise only applies to listen steps")
                } else if step.expect?.noPressSeconds != nil {
                    v.warnings.append("\(at): a learnNoise step records from its start; noPressSeconds is ignored")
                }
            }
            if let wait = step.expect?.noPressSeconds {
                if kind != nil, kind != .record, kind != .listen {
                    // The Envision's rows keep the message they always had.
                    v.errors.append("\(at): expect noPressSeconds only applies to record\(isListening ? " and listen" : "") steps")
                } else if !(1...Self.maxSeconds).contains(wait) {
                    v.errors.append("\(at): expect noPressSeconds \(Self.number(wait)) must be between 1 and \(Self.number(Self.maxSeconds))")
                }
            }
            if step.expect?.builtInEcho == true {
                if kind != nil, kind != .digital {
                    v.errors.append("\(at): expect builtInEcho only applies to digital steps")
                } else if step.controls.count != 1 || !ControlMapping.echoKeyIDs.contains(step.controls[0]) {
                    v.errors.append("\(at): expect builtInEcho needs exactly one control, and it must be a paddle or SAX key")
                }
            }
            if let background = step.expect?.background {
                if kind != nil, kind != .digital, kind != .trigger, kind != .held {
                    v.errors.append("\(at): expect background only applies to digital, trigger and held steps")
                }
                for id in background where !step.controls.contains(id) {
                    v.errors.append("\(at): expect background names \(id), which is not one of the step's controls (the control that is held first has to be one of them, or the step never starts)")
                }
            }
            if step.expect?.profileBack == true, kind != nil, kind != .digital {
                v.errors.append("\(at): expect profileBack only applies to digital steps")
            }
            if let volume = step.expect?.volume {
                if DevVolumeExpectation(rawValue: volume) == nil {
                    v.errors.append("\(at): expect volume \"\(volume)\" must be \(DevVolumeExpectation.words)")
                } else if kind != nil, kind != .digital {
                    v.errors.append("\(at): expect volume only applies to digital steps")
                }
            }
            if !(step.actions ?? []).isEmpty, kind != nil, kind != .held {
                v.errors.append("\(at): actions are only supported on held steps")
            }
            if kind == .held, let ms = step.inputPathActionsMs, step.effectiveSeconds < step.windowSeconds {
                v.warnings.append("\(at): seconds \(Self.number(step.effectiveSeconds)) is shorter than the actions need; the window follows the actions and runs \(Self.number(step.windowSeconds)) s (\(Self.number(Double(ms) / 1000)) s of actions + \(Self.number(DevStep.afterActionsSeconds)) s)")
            }
            for action in step.actions ?? [] {
                guard let t = action.toggleInputPath else { continue }
                for value in t.values where !Self.knownPaths.contains(value) {
                    v.errors.append("\(at): toggleInputPath value \"\(value)\" is not engine, shadow or driver")
                }
                if t.values.isEmpty || t.count < 1 || t.intervalMs < 1 {
                    v.errors.append("\(at): toggleInputPath needs values, a count of 1 or more and an intervalMs of 1 or more")
                }
            }
            Self.validateController(step, kind: kind, at: at, index: i, hardware: hardware, lights: lights,
                                    state: &controllerState, into: &v)
        }
        if underHold == true, hasControllerOps {
            v.errors.append("\(file): a template that runs under the hold (underHold) asks the controller for nothing: a run with controller ops gives the hold back first")
        }
        if requires?.hold == true, hasControllerOps {
            v.errors.append("\(file): a template that needs the hold (requires.hold) asks the controller for nothing: a run with controller ops gives the hold back first")
        }
        if hasControllerOps, paths != nil {
            v.errors.append("\(file): a template with controller ops runs once, on the chosen target (leave paths out)")
        }
        if isListening, paths != nil {
            v.errors.append("\(file): a listening template switches no input path (leave paths out)")
        }
        if typingBox != nil, !isListening { v.errors.append("\(file): typingBox belongs to a listening template (one with a match block)") }
        if watchAudio != nil, !isListening {
            v.errors.append("\(file): watchAudio belongs to a listening template (one with a match block)")
        }
        if let watch = watchUSBHolders {
            if !isListening { v.errors.append("\(file): watchUSBHolders belongs to a listening template (one with a match block)") }
            if watch.isEmpty { v.errors.append("\(file): watchUSBHolders is empty (leave it out, or list the interface classes to watch)") }
        }
        return v
    }

    /// `shows` of a step: only a listening template's steps may have it, each id once, and each must be a control of the device's
    /// bundled layout when the device has one (a device with no drawing has nothing to check against, and nothing to light).
    private func validateShows(_ step: DevStep, at: String, into v: inout Validation) {
        guard let shows = step.shows else { return }
        guard isListening else {
            v.errors.append("\(at): shows belongs to a listening template")
            return
        }
        if shows.isEmpty { v.errors.append("\(at): shows is empty (leave it out)") }
        var seen = Set<String>()
        let drawing = ControlLayout.loadBundled(forDevice: deviceID)
        for cid in shows {
            if !seen.insert(cid).inserted { v.errors.append("\(at): shows lists \(cid) twice") }
            if let drawing, drawing.control(id: cid) == nil { v.errors.append("\(at): shows names unknown control \(cid)") }
        }
    }

    /// The names of `listeningKinds` for a message ("ask").
    private static var listeningKindNames: String { listeningKinds.map(\.rawValue).joined(separator: " or ") }

    /// `device` and `match`: the controller must be registered (or "any"); a listening template names one concrete controller and at
    /// least one product; every other template runs only on a controller GDHub can decode, which is the Envision today.
    private func validateDevice(file: String, into v: inout Validation) {
        if let device {
            if device != Self.anyDevice, !DeviceRegistry.all.contains(where: { $0.id == device }) {
                v.errors.append("\(file): device \"\(device)\" is not a registered controller (use its id, or \"\(Self.anyDevice)\" for every controller)")
                return
            }
        }
        if let match {
            if device == nil || device == Self.anyDevice {
                v.errors.append("\(file): a listening template (match) must name one controller in device, not \(device == nil ? "leave it out" : "\"\(Self.anyDevice)\"")")
            }
            if match.productIds.isEmpty { v.errors.append("\(file): match lists no product ids") }
            let range = 0...0xFFFF
            if !range.contains(match.vendorId) || !match.productIds.allSatisfy(range.contains) || !(match.usagePages ?? []).allSatisfy(range.contains) {
                v.errors.append("\(file): match has an id out of range (0 to 0xffff)")
            }
            if let pages = match.usagePages, pages.isEmpty {
                v.errors.append("\(file): match usagePages is empty (leave it out to read every interface)")
            }
        } else if let device, device != DeviceRegistry.envisionID, device != Self.anyDevice {
            v.errors.append("\(file): GDHub cannot decode device \"\(device)\" yet, so only a listening template (match) may name it")
        }
    }

    /// 5 not 5.0; 0.5 stays 0.5.
    private static func number(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(d)
    }
}

// MARK: - Verdict

/// `{"verdict":"fail","reason":"…"}`; `pass` has no reason.
enum DevVerdict: Equatable, Codable {
    case pass
    case fail(String)
    case skipped(String)
    case inconclusive(String)
    case invalid(String)
    /// A `record` step: nothing was judged, the receiver's frames were stored. The reason says what was recorded.
    case recorded(String)

    var tag: String {
        switch self {
        case .pass: return "pass"
        case .fail: return "fail"
        case .skipped: return "skipped"
        case .inconclusive: return "inconclusive"
        case .invalid: return "invalid"
        case .recorded: return "recorded"
        }
    }

    var reason: String? {
        switch self {
        case .pass: return nil
        case .fail(let r), .skipped(let r), .inconclusive(let r), .invalid(let r), .recorded(let r): return r
        }
    }

    var isPass: Bool { self == .pass }

    private enum CodingKeys: String, CodingKey { case verdict, reason }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tag = try c.decode(String.self, forKey: .verdict)
        let reason = try c.value(.reason, "")
        switch tag {
        case "pass": self = .pass
        case "fail": self = .fail(reason)
        case "skipped": self = .skipped(reason)
        case "inconclusive": self = .inconclusive(reason)
        case "invalid": self = .invalid(reason)
        case "recorded": self = .recorded(reason)
        // A verdict from a newer build is shown, not guessed at.
        default: self = .inconclusive("unknown verdict \"\(tag)\"" + (reason.isEmpty ? "" : ": \(reason)"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tag, forKey: .verdict)
        try c.encodeIfPresent(reason, forKey: .reason)
    }
}

// MARK: - Run report

/// One raw input report of the virtual pad as it was read.
struct DevRawReport: Codable, Equatable {
    enum Phase: String, Codable { case ready, window, release }

    /// Milliseconds from the window start; negative in the ready phase.
    var tMs: Double
    var id: UInt8
    /// Space-separated hex, ID byte first: `01 00 80 …`.
    var bytes: String
    var phase: Phase

    init(tMs: Double, id: UInt8, bytes: [UInt8], phase: Phase) {
        self.tMs = tMs
        self.id = id
        self.bytes = Self.hex(bytes)
        self.phase = phase
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tMs = try c.value(.tMs, 0)
        id = try c.value(.id, 0)
        bytes = try c.value(.bytes, "")
        phase = try c.value(.phase, .window)
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }

    var byteValues: [UInt8] { bytes.split(separator: " ").compactMap { UInt8($0, radix: 16) } }
}

/// One receiver report (0x06) stored by a step that records the receiver: `n` counts every report 0x06 the app received
/// since the run started, `t` is milliseconds from the step's window start (negative before it), `hex` the 16 bytes,
/// space-separated like `DevRawReport.bytes`. Only a report whose non-stick bytes (9 to 15) differ from the previous
/// report is stored, plus the first report of the step, so the reports in between are equal to the one before the gap.
struct DevReceiverFrame: Codable, Equatable {
    var n: Int
    var t: Double
    var hex: String

    init(n: Int, t: Double, bytes: [UInt8]) {
        self.n = n
        self.t = t
        self.hex = DevRawReport.hex(bytes)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = try c.value(.n, 0)
        t = try c.value(.t, 0)
        hex = try c.value(.hex, "")
    }

    var byteValues: [UInt8] { hex.split(separator: " ").compactMap { UInt8($0, radix: 16) } }
}

struct DevMetrics: Codable, Equatable {
    /// Reports read from the pad during the window and the release tail.
    var padReports = 0
    /// How many of them changed the held state at all (exact, no tolerance).
    var padChanged = 0
    var rawDropped = 0
    /// Frames the GUI saw from the receiver: labelled "frames seen by the GUI".
    var framesSeen = 0
    var framesPerSecond = 0.0
    var movingMs = 0.0
    /// Pad changes the receiver frames should have produced (the reference), if it was available.
    var expectedChanges: Int?
    /// `padChanged / expectedChanges`.
    var lossRatio: Double?
    /// First pad change minus first reference change, milliseconds.
    var onsetMs: Double?
    /// Fixed keys per kind: see `DevJudge`.
    var values: [String: Double] = [:]
    var detail = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        padReports = try c.value(.padReports, 0)
        padChanged = try c.value(.padChanged, 0)
        rawDropped = try c.value(.rawDropped, 0)
        framesSeen = try c.value(.framesSeen, 0)
        framesPerSecond = try c.value(.framesPerSecond, 0)
        movingMs = try c.value(.movingMs, 0)
        expectedChanges = try c.decodeIfPresent(Int.self, forKey: .expectedChanges)
        lossRatio = try c.decodeIfPresent(Double.self, forKey: .lossRatio)
        onsetMs = try c.decodeIfPresent(Double.self, forKey: .onsetMs)
        values = try c.value(.values, [:])
        detail = try c.value(.detail, "")
    }
}

struct DevEffectivePath: Codable, Equatable {
    var atReady: String?
    var atStart: String?
    var atEnd: String?
    init(atReady: String? = nil, atStart: String? = nil, atEnd: String? = nil) {
        self.atReady = atReady; self.atStart = atStart; self.atEnd = atEnd
    }
}

/// The controller's onboard profile slot (the light colour) as the app knew it at the step's Go and at its end, from the
/// slot events the run was fed (never an extra read). nil = not known then.
struct DevAttemptProfile: Codable, Equatable {
    var atStart: Int?
    var atEnd: Int?

    init(atStart: Int? = nil, atEnd: Int? = nil) { self.atStart = atStart; self.atEnd = atEnd }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        atStart = try? c.decodeIfPresent(Int.self, forKey: .atStart)
        atEnd = try? c.decodeIfPresent(Int.self, forKey: .atEnd)
    }
}

/// The engine's controller-hold as the app saw it (its mirror of the engine status) at one moment of a run: the state word, the lapses
/// in the last minute, and the lapses and set-ups since the engine started.
struct DevHoldStatus: Codable, Equatable {
    var state = ""
    var lapses = 0
    var lapsesTotal = 0
    var setUps = 0

    init() {}

    init(_ r: HoldReadout) {
        state = r.state.rawValue
        lapses = r.lapses
        lapsesTotal = r.lapsesTotal
        setUps = r.setUpsTotal
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.value(.state, "")
        lapses = try c.value(.lapses, 0)
        lapsesTotal = try c.value(.lapsesTotal, 0)
        setUps = try c.value(.setUps, 0)
    }
}

/// The hold's status at a step's start and at its end, for a template that runs `underHold`. Absent for every other run.
struct DevAttemptHold: Codable, Equatable {
    var atStart: DevHoldStatus?
    var atEnd: DevHoldStatus?

    init(atStart: DevHoldStatus? = nil, atEnd: DevHoldStatus? = nil) { self.atStart = atStart; self.atEnd = atEnd }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        atStart = try? c.decodeIfPresent(DevHoldStatus.self, forKey: .atStart)
        atEnd = try? c.decodeIfPresent(DevHoldStatus.self, forKey: .atEnd)
    }
}

struct DevAttempt: Codable, Equatable {
    var startedNs: UInt64 = 0
    var readyNs: UInt64 = 0
    var windowStartNs: UInt64 = 0
    var windowEndNs: UInt64 = 0
    var superseded = false
    /// "Run anyway" after a path confirmation timed out.
    var pathUnconfirmed = false
    var verdict: DevVerdict = .inconclusive("not judged")
    var metrics = DevMetrics()
    /// The pad state the judge started from (nil = no report had been seen).
    var entryState: PadDecodedState?
    /// The last report of each ID before the step, as hex.
    var entryRaw: [String] = []
    var effectivePath = DevEffectivePath()
    var raw: [DevRawReport] = []
    /// What the Mac's volume did, for a step with `expect.volume`; absent otherwise.
    var volume: DevVolumeResult?
    /// The receiver's reports during the step, for a `record` step or a template with `recordReceiver`; absent otherwise.
    var receiver: [DevReceiverFrame]?
    /// How many changed reports did not fit under `DevRecorder.maxFramesPerStep`; absent when none were left out.
    var receiverDropped: Int?
    /// The hiding check of a step with a remapped paddle or SAX key in a template that records the receiver; absent
    /// otherwise.
    var hiding: DevHiding?
    /// A step on an untouched paddle or SAX key (`builtInEcho`): the pad item the press brought, in the owner's words
    /// ("D-pad down"); several joined with ", then " when the presses differed. `dev-run-compare.py` compares it between the
    /// App and the Driver pass. Absent for every other step.
    var echoItem: String?
    /// The profile slot at the step's Go and at its end; absent when the app had no reading at either time.
    var profile: DevAttemptProfile?
    /// A run of a template with `underHold`: the engine's hold status at the step's start and at its end, as the app's mirror had it;
    /// absent for every other run (their report bytes do not change).
    var hold: DevAttemptHold?
    /// A step that records the receiver: the software events (input reports 0x03 of the control interface) and the consumer
    /// reports (0x11, the volume keys) that arrived during the step, as `{t, hex}` with `t` in ms like `receiver`. Absent when
    /// none arrived (the step's `receiver` key says it recorded). At most `DevRecorder.maxFramesPerStep` each; the dropped
    /// count says how many did not fit.
    var softwareEvents: [DevTimedHex]?
    var softwareEventsDropped: Int?
    var consumer: [DevTimedHex]?
    var consumerDropped: Int?
    /// A step with controller ops: what each op sent and what the controller answered. Absent for every other step.
    var controller: [DevControllerOpRecord]?
    /// The owner went back to this step after the controller had been changed: the step's `controller` records start with a
    /// `restore` and the earlier steps' ops made again, then its own. Encoded only when true (a report from before it existed
    /// has no key); the readers mark the attempt.
    var afterBackRestore: Bool?
    /// An ask step: the answer the owner gave, the time from the question to the click in ms, and for a timed question that
    /// ran out `timedOut` (then there is no answer). Absent for every other step.
    var answer: String?
    var answeredMs: Double?
    var timedOut: Bool?
    /// A record step whose window was opened by a software event (input report 0x03: a key handed to the app does not show in
    /// report 0x06 any more) and not by a receiver report: the word `softwareEvent`. Absent when a receiver report opened it
    /// (as always) and for every other step. A record step that ended for want of a press (`expect.noPressSeconds`) has
    /// `timedOut: true` and no window.
    var pressSource: String?
    /// A record step whose press came before the step said Go and was counted (its control was seen at rest in the step first).
    /// Absent otherwise.
    var earlyPress: Bool?
    /// An ask answered in the owner's own words (`answer` holds them) rather than with a button. Absent otherwise.
    var typed: Bool?
    /// A step of a listening run (every step of one, asks too): the reports the tap read, kept as `{n, t, src, id, hex}`. A report whose
    /// press-class bits changed is kept whole; one where only motion or noise bits changed, every Nth. `deviceReportsDropped` says how
    /// many did not fit under `DevRecorder.maxFramesPerStep`. Absent for every other run (their report bytes do not change).
    var deviceReports: [DevDeviceReport]?
    var deviceReportsDropped: Int?
    /// Per interface and report id: how often each byte changed, its lowest and highest value, its first and last, and the first and
    /// last 50 reports whole.
    var deviceSummary: [DevDeviceSummary]?
    /// USB arrivals and departures of the template's vendor, and HID interfaces of the listed products attaching and detaching, with
    /// their times (ms from the step's window start).
    var usbEvents: [DevUSBEvent]?
    var interfaceEvents: [DevInterfaceEvent]?
    /// A hands-still step (`expect.learnNoise`): the run's noise mask as it stood when the step ended.
    var learnedNoise: [DevNoiseEntry]?
    /// A listening run of a template with `watchAudio`: the changes of the Mac's sound devices (volume, mute, data source, default
    /// device) in the step, with their times (ms from the step's window start). `audioEventsDropped` says how many did not fit.
    var audioEvents: [DevAudioEvent]?
    var audioEventsDropped: Int?
    /// A listening run of a template with `watchUSBHolders`: who held each watched USB interface at the step's start and at its end
    /// (process names, no pid), with the time (ms from the step's window start).
    var usbHolders: [DevUSBHolderRecord]?
    /// A run of a template with `watchPad`: what the registry said about GDHub's pad at the step's start and at its end (ms from the run's start).
    var padRegistry: [DevPadRegistryRecord]?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedNs = try c.value(.startedNs, 0)
        readyNs = try c.value(.readyNs, 0)
        windowStartNs = try c.value(.windowStartNs, 0)
        windowEndNs = try c.value(.windowEndNs, 0)
        superseded = try c.value(.superseded, false)
        pathUnconfirmed = try c.value(.pathUnconfirmed, false)
        verdict = try c.value(.verdict, DevVerdict.inconclusive("not judged"))
        metrics = try c.value(.metrics, DevMetrics())
        entryState = try c.decodeIfPresent(PadDecodedState.self, forKey: .entryState)
        entryRaw = try c.value(.entryRaw, [])
        effectivePath = try c.value(.effectivePath, DevEffectivePath())
        raw = try c.value(.raw, [])
        volume = try c.decodeIfPresent(DevVolumeResult.self, forKey: .volume)
        receiver = try c.decodeIfPresent([DevReceiverFrame].self, forKey: .receiver)
        receiverDropped = try c.decodeIfPresent(Int.self, forKey: .receiverDropped)
        hiding = try c.decodeIfPresent(DevHiding.self, forKey: .hiding)
        echoItem = try c.decodeIfPresent(String.self, forKey: .echoItem)
        profile = try? c.decodeIfPresent(DevAttemptProfile.self, forKey: .profile)
        hold = try? c.decodeIfPresent(DevAttemptHold.self, forKey: .hold)
        softwareEvents = try? c.decodeIfPresent([DevTimedHex].self, forKey: .softwareEvents)
        softwareEventsDropped = try? c.decodeIfPresent(Int.self, forKey: .softwareEventsDropped)
        consumer = try? c.decodeIfPresent([DevTimedHex].self, forKey: .consumer)
        consumerDropped = try? c.decodeIfPresent(Int.self, forKey: .consumerDropped)
        controller = try? c.decodeIfPresent([DevControllerOpRecord].self, forKey: .controller)
        afterBackRestore = try? c.decodeIfPresent(Bool.self, forKey: .afterBackRestore)
        answer = try? c.decodeIfPresent(String.self, forKey: .answer)
        answeredMs = try? c.decodeIfPresent(Double.self, forKey: .answeredMs)
        timedOut = try? c.decodeIfPresent(Bool.self, forKey: .timedOut)
        pressSource = try? c.decodeIfPresent(String.self, forKey: .pressSource)
        earlyPress = try? c.decodeIfPresent(Bool.self, forKey: .earlyPress)
        typed = try? c.decodeIfPresent(Bool.self, forKey: .typed)
        deviceReports = try? c.decodeIfPresent([DevDeviceReport].self, forKey: .deviceReports)
        deviceReportsDropped = try? c.decodeIfPresent(Int.self, forKey: .deviceReportsDropped)
        deviceSummary = try? c.decodeIfPresent([DevDeviceSummary].self, forKey: .deviceSummary)
        usbEvents = try? c.decodeIfPresent([DevUSBEvent].self, forKey: .usbEvents)
        interfaceEvents = try? c.decodeIfPresent([DevInterfaceEvent].self, forKey: .interfaceEvents)
        learnedNoise = try? c.decodeIfPresent([DevNoiseEntry].self, forKey: .learnedNoise)
        audioEvents = try? c.decodeIfPresent([DevAudioEvent].self, forKey: .audioEvents)
        audioEventsDropped = try? c.decodeIfPresent(Int.self, forKey: .audioEventsDropped)
        usbHolders = try? c.decodeIfPresent([DevUSBHolderRecord].self, forKey: .usbHolders)
        padRegistry = try? c.decodeIfPresent([DevPadRegistryRecord].self, forKey: .padRegistry)
    }
}

/// What the run found out about "the controller's own button for a remapped key is hidden": per press, the item the
/// echo filter read for the key and how, and what the receiver's raw reports say about it. The step's verdict is not
/// changed by it (a leak is a pad failure the judge already reports); this says how much a pass proves.
struct DevHiding: Codable, Equatable {
    /// One line per press of a remapped key.
    struct Press: Codable, Equatable {
        /// The key's control id.
        var control = ""
        /// Index of the receiver report of the press (`DevReceiverFrame.n`).
        var press = 0
        /// The item the filter read for the key, in the owner's words ("D-pad right").
        var item = ""
        /// How it was found: `seen` (it came on with the press), `confirmed` (it was already on and the report agreed),
        /// `other` (the press showed another item than the stored one) or `unconfirmed` (neither).
        var found = ""
        /// `hidden` (conclusive), `cannot judge` or `not exercised`.
        var result = ""
        /// The wording of `cannot judge` and `not exercised`; empty for `hidden`.
        var reason = ""

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            control = try c.value(.control, "")
            press = try c.value(.press, 0)
            item = try c.value(.item, "")
            found = try c.value(.found, "")
            result = try c.value(.result, "")
            reason = try c.value(.reason, "")
        }
    }

    /// Every remapped key of the step had at least one conclusive press.
    var conclusive = false
    /// The sentence the result table shows under the verdict.
    var line = ""
    var presses: [Press] = []

    init() {}
    init(conclusive: Bool, line: String, presses: [Press]) {
        self.conclusive = conclusive; self.line = line; self.presses = presses
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conclusive = try c.value(.conclusive, false)
        line = try c.value(.line, "")
        presses = try c.value(.presses, [])
    }
}

struct DevStepResult: Codable, Equatable {
    var index = 0
    var stepId = ""
    var kind = ""
    var controls: [String] = []
    var expected = DevExpectedItems()
    /// The last attempt carries the verdict; earlier ones were superseded by Back or a re-run.
    var attempts: [DevAttempt] = []

    var verdict: DevVerdict? { attempts.last?.verdict }

    init(index: Int, stepId: String, kind: String, controls: [String], expected: DevExpectedItems, attempts: [DevAttempt] = []) {
        self.index = index; self.stepId = stepId; self.kind = kind; self.controls = controls
        self.expected = expected; self.attempts = attempts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.value(.index, 0)
        stepId = try c.value(.stepId, "")
        kind = try c.value(.kind, "")
        controls = try c.value(.controls, [])
        expected = try c.value(.expected, DevExpectedItems())
        attempts = try c.value(.attempts, [])
    }
}

/// One change of the engine's tap status during the run.
struct DevPathEvent: Codable, Equatable {
    var tMs: Double = 0
    var armed = ""
    var fallback: String?
    var latched: String?
    var liveUnavailable = false
    var mappingNote: String?
    /// Set on an event that records a path write the run made during a step (a hand-over): the value written. `armed`
    /// and the rest are what the engine reported at that moment.
    var wrote: String?
    /// Set on an event that records what a pad trial did (the PlayStation pad row): the op, and what the engine answered. Left out of the file when nil.
    var padTrial: String?

    init(tMs: Double = 0, armed: String = "", fallback: String? = nil, latched: String? = nil,
         liveUnavailable: Bool = false, mappingNote: String? = nil, wrote: String? = nil, padTrial: String? = nil) {
        self.padTrial = padTrial
        self.tMs = tMs; self.armed = armed; self.fallback = fallback; self.latched = latched
        self.liveUnavailable = liveUnavailable; self.mappingNote = mappingNote; self.wrote = wrote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tMs = try c.value(.tMs, 0)
        armed = try c.value(.armed, "")
        fallback = try c.decodeIfPresent(String.self, forKey: .fallback)
        latched = try c.decodeIfPresent(String.self, forKey: .latched)
        liveUnavailable = try c.value(.liveUnavailable, false)
        mappingNote = try c.decodeIfPresent(String.self, forKey: .mappingNote)
        wrote = try c.decodeIfPresent(String.self, forKey: .wrote)
        padTrial = try c.decodeIfPresent(String.self, forKey: .padTrial)
    }
}

/// The decode table a report was read with, so a report stays interpretable after the tables change.
struct DevDecodeTable: Codable, Equatable {
    struct Report: Codable, Equatable { var id: Int; var length: Int }
    struct Placement: Codable, Equatable { var reportIndex: Int; var item: Int; var bitOffset: Int; var bits: Int; var encoding: Int }
    var reports: [Report] = []
    var placements: [Placement] = []

    init() {}

    init(reports: [GDHMTable.Report], placements: [GDHMTable.Placement]) {
        self.reports = reports.map { Report(id: Int($0.id), length: Int($0.length)) }
        self.placements = placements.map {
            Placement(reportIndex: Int($0.reportIndex), item: Int($0.item), bitOffset: Int($0.bitOffset), bits: Int($0.bits), encoding: Int($0.encoding))
        }
    }

    static var current: DevDecodeTable {
        DevDecodeTable(reports: MapBlobEncoder.xboxBT16Reports, placements: MapBlobEncoder.xboxBT16Placements)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reports = try c.value(.reports, [])
        placements = try c.value(.placements, [])
    }
}

struct DevRunHeader: Codable, Equatable {
    var appBuild = ""
    var engineBuild: String?
    var dextBuild: String?
    var guiMode = ""
    var padIdentity = ""
    var readerMatched = 0
    var vpadMaxRateHz = 0.0
    var xlateCore = ""
    var mapping = ControlMapping()
    /// SHA-256 of the mapping as sorted-keys JSON.
    var mappingHash = ""
    var templateId = ""
    var templateVersion = 1
    var templateSha256 = ""
    var decodeTable = DevDecodeTable()
    /// The controller the run was for (a `DeviceRegistry` id). Left out for the Envision Pro, so its reports keep their bytes.
    var device: String?
    /// A listening run only: the USB device the tap read (ids, product string, release number, and per HID interface its usage pairs,
    /// descriptor hash, report sizes and the other programs holding it open; never a serial), and the other identities the run saw
    /// when the receiver came back as another product. Left out of every other run, so the Envision's reports keep their bytes.
    var usbDevice: DevUSBDeviceBlock?
    var otherUsbDevices: [DevUSBDeviceBlock]?
    /// A listening run of a template with `watchAudio`: the sound devices watched, with their values when the watch began on them.
    /// Left out of every other run.
    var audioDevices: [DevAudioDeviceBlock]?
    /// The controller's profile slot (0, 1, 2 …) as the app last knew it before the run started, and that slot's name from the
    /// lights description ("Green"); absent when the app had no reading.
    var profileAtStart: Int?
    var profileName: String?
    /// A run with controller ops only: whether the controller was still changed when the run ended (a write was made and the
    /// restore was not confirmed), and what the restore found. Absent from every other report.
    var controllerChanged: Bool?
    var restore: DevControllerRestoreRecord?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appBuild = try c.value(.appBuild, "")
        engineBuild = try c.decodeIfPresent(String.self, forKey: .engineBuild)
        dextBuild = try c.decodeIfPresent(String.self, forKey: .dextBuild)
        guiMode = try c.value(.guiMode, "")
        padIdentity = try c.value(.padIdentity, "")
        readerMatched = try c.value(.readerMatched, 0)
        vpadMaxRateHz = try c.value(.vpadMaxRateHz, 0)
        xlateCore = try c.value(.xlateCore, "")
        mapping = try c.value(.mapping, ControlMapping())
        mappingHash = try c.value(.mappingHash, "")
        templateId = try c.value(.templateId, "")
        templateVersion = try c.value(.templateVersion, 1)
        templateSha256 = try c.value(.templateSha256, "")
        decodeTable = try c.value(.decodeTable, DevDecodeTable())
        device = try? c.decodeIfPresent(String.self, forKey: .device)
        usbDevice = try? c.decodeIfPresent(DevUSBDeviceBlock.self, forKey: .usbDevice)
        otherUsbDevices = try? c.decodeIfPresent([DevUSBDeviceBlock].self, forKey: .otherUsbDevices)
        audioDevices = try? c.decodeIfPresent([DevAudioDeviceBlock].self, forKey: .audioDevices)
        profileAtStart = try? c.decodeIfPresent(Int.self, forKey: .profileAtStart)
        profileName = try? c.decodeIfPresent(String.self, forKey: .profileName)
        controllerChanged = try? c.decodeIfPresent(Bool.self, forKey: .controllerChanged)
        restore = try? c.decodeIfPresent(DevControllerRestoreRecord.self, forKey: .restore)
    }
}

struct DevRunReport: Codable, Equatable {
    static let schemaVersion = 1

    var schema = DevRunReport.schemaVersion
    /// ISO-8601 with the local offset, e.g. `2026-11-09T14:03:22+01:00`.
    var startedAt = ""
    var endedAt: String?
    /// The run's time zero on `LatencyMeter.nowNs()`.
    var t0Ns: UInt64 = 0
    var complete = false
    var requestedPath = ""
    /// What the engine reported it was armed with, never the request.
    var effectivePath: String?
    var pathEvents: [DevPathEvent] = []
    var header = DevRunHeader()
    var steps: [DevStepResult] = []
    var notes: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.value(.schema, DevRunReport.schemaVersion)
        if schema > DevRunReport.schemaVersion { throw DevSchemaError(found: schema, supported: DevRunReport.schemaVersion) }
        startedAt = try c.value(.startedAt, "")
        endedAt = try c.decodeIfPresent(String.self, forKey: .endedAt)
        t0Ns = try c.value(.t0Ns, 0)
        complete = try c.value(.complete, false)
        requestedPath = try c.value(.requestedPath, "")
        effectivePath = try c.decodeIfPresent(String.self, forKey: .effectivePath)
        pathEvents = try c.value(.pathEvents, [])
        header = try c.value(.header, DevRunHeader())
        steps = try c.value(.steps, [])
        notes = try c.value(.notes, [])
    }

    /// nil for garbage or a newer schema.
    static func decode(_ data: Data) -> DevRunReport? { try? JSONDecoder().decode(DevRunReport.self, from: data) }

    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// ISO-8601 with the offset of `timeZone` (the local zone by default).
    static func iso(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = timeZone
        return f.string(from: date)
    }

    static func date(fromISO s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
